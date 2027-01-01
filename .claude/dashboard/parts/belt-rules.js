// SPDX-License-Identifier: Apache-2.0
// On the belt's rules on Control Tower v2 (panels/belt.js, parts/belt-inspect.js, parts/belt-reviews.js), with no
// page: the Stages column a card is in, the columns, the Push column's box of each project, the follow-ups queued
// and held in scope, the words of a card's
// split, of its slot beyond the cap and of what it does while it waits behind another card, its Done-when count, the judge's full breakdown of a review and its chips' lists (JUDGE), what came of a finding's fix, the Card Inspector's tabs (and Diff summary helpers)
// and the chip of the review that passed before a card gets ready to land, the words of a waiting row, whether a
// card's skipped test still holds and what a row says in place of a model.
// Each takes data and gives data: window.BELT_RULES holds them. dashboard-logic.ct2-belt.test.mjs tests them.
(() => {
  'use strict';
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const list = (v) => (Array.isArray(v) ? v : []);
  const cliNames = { claude: 'Claude Code', codex: 'Codex CLI', opencode: 'OpenCode', antigravity: 'Antigravity', unknown: 'Unknown CLI' };
  const CLI_ORDER = { claude: 0, codex: 1, antigravity: 2, opencode: 3, unknown: 4, api: 5 };
  // The weekly guard can report a five-hour hold. Never use that reading as a week's percentage.
  function usageRows(machine, board, health, cards, only, { cliOf, SEATS }) {
    const rows = [], shared = new Map(), lim = health?.limit, seenClis = new Set();
    const hostName = health?.host?.local === true ? null : (health?.host?.name ?? null);
    const logins = list(health?.accounts?.list).filter((x) => x && typeof x === 'object');
    const hasLocalLogin = logins.some((x) => x.machine == null);
    // A login without an email joins the row that holds its machine and login name (or host alias), as on Health Status.
    // The implicit default folder (~/.claude, alias null) is kept distinct from a literal account named "default".
    const byLogin = new Map();
    const aliasesOf = (name, listed, isDefault) => {
      const listedNames = list(listed).filter((n) => typeof n === 'string' && n);
      const rawName = typeof name === 'string' && name ? name : null;
      const base = isDefault === true
        ? [null, ...listedNames, ...(rawName && rawName !== 'default' ? [rawName] : [])]
        : [rawName, ...listedNames];
      return [...new Set(base)];
    };
    const loginKey = (machineName, alias) => (alias === null ? `claude-default:${machineName ?? ''}` : `claude:${machineName ?? ''}:${alias}`);
    const loginMatches = (x, machineName, name, isDefault = false) => (x.machine ?? null) === machineName
      && aliasesOf(x.name, x.listedAs, x.default).includes(isDefault ? null : (typeof name === 'string' && name ? name : null));
    const claudeKey = (email, machineName, name, listed, isDefault) => {
      const loginKeys = aliasesOf(name, listed, isDefault).map((a) => loginKey(machineName, a));
      const key = email ? `email:${email}` : loginKeys.map((k) => byLogin.get(k)).find(Boolean) || loginKeys[0];
      for (const k of loginKeys) if (!byLogin.has(k)) byLogin.set(k, key);
      return key;
    };
    const boardParts = board && typeof board === 'object' ? [board, ...Object.values(board.others || {})].filter((p) => p && typeof p === 'object') : [];
    const partOf = (repo) => boardParts.find((p) => p.repo === repo);
    const projectSeats = (project, part, repo) => {
      const out = [];
      const push = (cli, name, model) => { if (cli) out.push({ cli, name, model }); };
      for (const [key, name] of SEATS) {
        if (key === 'judge' && (part?.control?.judgeOn === false || project?.models?.judge?.on === false)) continue;
        const s = part?.modelSettings?.[key] || project?.models?.[key];
        if (s?.agent || s?.cli || s?.model) push(s.agent || s.cli || cliOf(s, s.model) || 'unknown', name, s.model);
      }
      for (const [key, seat] of Object.entries(part?.modelSettings || {})) {
        if (!SEATS.some(([k]) => k === key) && (seat?.agent || seat?.cli)) push(seat.agent || seat.cli, key, seat.model);
      }
      for (const c of list(cards)) {
        if (c?.repo !== repo) continue;
        for (const s of [c, ...list(c.track?.records)]) {
          if (s?.cli || s?.model) push(s.cli || cliOf(null, s.model), null, s.model);
        }
      }
      return out;
    };
    // Check Antigravity non-Gemini models across all projects before the loop so visibility never depends on order or `only`.
    let agNonGemini = false;
    const seenRepos = new Set();
    const checkNonGemini = (s) => {
      if (s.cli === 'antigravity' && typeof s.model === 'string' && s.model && !/^gemini/i.test(s.model)) agNonGemini = true;
    };
    for (const project of list(machine?.projects)) {
      const repo = project?.repo;
      if (!repo) continue;
      seenRepos.add(repo);
      projectSeats(project, partOf(repo), repo).forEach(checkNonGemini);
    }
    for (const part of boardParts) {
      if (!part.repo || seenRepos.has(part.repo)) continue;
      projectSeats(null, part, part.repo).forEach(checkNonGemini);
    }
    function addReading(key, row) {
      const prev = shared.get(key);
      if (!prev) {
        shared.set(key, row);
        rows.push(row);
        return;
      }
      prev.projects = [...new Set([...prev.projects, ...row.projects])];
      prev.names = [...new Set([...prev.names, ...row.names])];
      if (row.message) return;
      // A newer reading can remove a window. Only fill gaps from the same sample.
      const newer = num(row.week?.pct) && (!num(prev.week?.pct) || (Date.parse(row.readAt) || 0) > (Date.parse(prev.readAt) || 0));
      if (newer) prev.readAt = row.readAt;
      prev.error ||= row.error;
      for (const k of ['week', 'five']) {
        if (!row[k]) continue;
        if (!prev[k]) prev[k] = { ...row[k] };
        const marks = [prev[k].mark, row[k].mark].filter(num);
        if (newer || (row.readAt === prev.readAt && !num(prev[k].pct) && num(row[k].pct))) prev[k] = { ...row[k] };
        if (marks.length) prev[k].mark = Math.min(...marks);
      }
    }
    const addCodex = (base) => {
      seenClis.add('codex');
      const accts = list(lim?.codexAccounts).filter((c) => c && typeof c === 'object');
      const items = accts.length ? accts : [lim?.codex].filter((c) => c && typeof c === 'object');
      if (!items.length) {
        addReading('codex', { ...base, readAt: null, week: { pct: null } });
        return;
      }
      for (const cx of items) {
        const acct = typeof cx.account === 'string' && cx.account.trim() ? cx.account.trim() : null;
        const key = acct ? `codex:${acct.toLowerCase()}` : 'codex';
        addReading(key, {
          ...base, account: acct, readAt: cx.readAt || null, error: cx.error || null,
          week: { pct: cx.usedPct, reset: cx.resetsAt }, five: { pct: cx.fiveHour?.usedPct, reset: cx.fiveHour?.end },
        });
      }
    };
    const addAntigravity = (base) => {
      seenClis.add('antigravity');
      const ag = lim?.antigravity;
      const groups = list(ag?.groups).filter((g) => g && typeof g === 'object' && typeof g.name === 'string');
      const shown = groups.filter((g) => !/claude\s+and\s+gpt/i.test(g.name)
        || agNonGemini || (num(g.usedPct) && g.usedPct > 0) || (num(g.fiveHour?.usedPct) && g.fiveHour.usedPct > 0));
      if (shown.length) {
        for (const g of shown) {
          addReading(`antigravity:${g.name}`, {
            ...base, group: g.name, title: `Antigravity: ${g.name}`, readAt: ag?.readAt || null, error: ag?.error || null,
            week: { pct: num(g.usedPct) ? g.usedPct : null, reset: g.resetsAt || null },
            five: { pct: num(g.fiveHour?.usedPct) ? g.fiveHour.usedPct : null, reset: g.fiveHour?.end || null },
          });
        }
      } else {
        addReading('antigravity', {
          ...base, title: 'Antigravity', readAt: ag?.readAt || null, error: ag?.error || null,
          week: { pct: null }, message: ag?.error ? undefined : 'Not read',
        });
      }
    };
    for (const project of list(machine?.projects)) {
      const repo = project?.repo;
      if (!repo || (only && only !== repo)) continue;
      const part = partOf(repo);
      const guard = part?.guard || list(health?.records).find((r) => r?.repo === repo)?.guard;
      const seats = new Map();
      const add = (cli, name) => {
        if (!cli) return;
        if (!seats.has(cli)) seats.set(cli, new Set());
        if (name) seats.get(cli).add(name);
      };
      for (const s of projectSeats(project, part, repo)) add(s.cli, s.name);
      const accounts = list(health?.limits).filter((a) => a?.repo === repo);
      if (accounts.length) add('claude');
      for (const [cli, names] of seats) {
        const base = { projects: [repo], cli, title: Object.hasOwn(cliNames, cli) ? cliNames[cli] : cli, names: [...names] };
        if (cli === 'claude') {
          seenClis.add('claude');
          for (const a of accounts.length ? accounts : [null]) {
            const g = !a || (a.account || null) === (guard?.account || null) ? guard : null;
            const weekly = g?.window !== 'five_hour';
            // With several accounts the two guard leaders can be different logins.
            const five = accounts.length <= 1 || !weekly ? g : null;
            const account = a ? a.account : g?.account;
            const loginName = typeof account === 'string' && account ? account : null;
            const matched = logins.filter((x) => (a?.email && x.email ? x.email === a.email : loginMatches(x, hostName, loginName, loginName === null)));
            const login = matched.find((x) => x.cards) || matched[0];
            const roles = accounts.length <= 1 ? base.names : list(a.uses).map((use) => ({ build: 'Builder', review: 'Reviewer', fix: 'Fix' })[use] || use);
            const key = a?.email || login?.email;
            const hostMatched = matched.filter((x) => (x.machine ?? null) === hostName);
            const slotDefault = loginName === null || hostMatched.some((x) => x.default === true);
            const slotAliases = [...new Set(hostMatched.flatMap((x) => aliasesOf(x.name, x.listedAs, x.default)).filter((n) => typeof n === 'string'))];
            const slotKey = claudeKey(key, hostName, loginName, slotAliases, slotDefault);
            const rowBase = { ...base, names: roles, machine: hostName, email: key || null, account: account || (accounts.length > 1 ? 'Default account' : null) };
            addReading(slotKey, { ...rowBase, readAt: a?.readAt || g?.readAt, error: login?.error || g?.said,
              week: { pct: a ? a.pct : weekly ? g?.reading : null, mark: project.guard, reset: (weekly && g?.resetsAt) || login?.resetsAt },
              five: { pct: five?.fiveHourReading ?? login?.fiveHourPct, mark: five || num(login?.fiveHourPct) ? guard?.fiveHourAt : null, reset: five?.fiveHourResetsAt } });
            // Pick the newest reading across all matching logins (Board and build machines), matching health-snap.js.
            for (const x of matched) {
              if (!num(x.usedPct) && !x.error) continue;
              addReading(slotKey, { ...rowBase, readAt: x.readAt || null, error: x.error || null,
                week: { pct: x.usedPct, reset: x.resetsAt || null },
                five: { pct: x.fiveHourPct, mark: num(x.fiveHourPct) ? guard?.fiveHourAt : null, reset: null } });
            }
          }
        } else if (cli === 'codex') {
          addCodex(base);
        } else if (cli === 'antigravity') {
          addAntigravity(base);
        } else {
          addReading(cli, { ...base, message: 'This CLI gives no limits' });
        }
      }
    }
    // Include every uncovered Claude login reading (e.g. a separate Board login) so all views match.
    for (const x of logins) {
      if (!num(x.usedPct) && !x.error) continue;
      const loginName = x.name || 'default';
      addReading(claudeKey(x.email, x.machine ?? null, x.name, x.listedAs, x.default), {
        projects: [], cli: 'claude', title: cliNames.claude, names: [],
        account: loginName, machine: x.machine ?? null, email: x.email || null,
        readAt: x.readAt || null, error: x.error || null,
        week: { pct: num(x.usedPct) ? x.usedPct : null, reset: x.resetsAt || null },
        five: { pct: num(x.fiveHourPct) ? x.fiveHourPct : null, reset: null },
      });
    }
    if (num(lim?.usedPct)) {
      const hlEmail = typeof lim?.account?.email === 'string' && lim.account.email ? lim.account.email : null;
      const covered = hlEmail ? shared.has(`email:${hlEmail}`) : hasLocalLogin;
      if (!covered) {
        addReading(claudeKey(hlEmail, null, null, [], true), {
          projects: [], cli: 'claude', title: cliNames.claude, names: [],
          account: 'default', machine: null, email: hlEmail,
          readAt: lim?.readAt || null, error: null,
          week: { pct: lim.usedPct, reset: lim?.resetsAt || null },
          five: { pct: num(lim?.fiveHour?.usedPct) ? lim.fiveHour.usedPct : null, reset: lim?.fiveHour?.end || null },
        });
      }
    }
    const claudeAcctCounts = {};
    for (const r of rows) {
      if (r.cli !== 'claude') continue;
      const label = r.account || 'default';
      claudeAcctCounts[label] = (claudeAcctCounts[label] || 0) + 1;
    }
    const claudeTotal = rows.filter((r) => r.cli === 'claude').length;
    for (const r of rows) {
      if (r.cli !== 'claude') continue;
      const label = r.account || 'default';
      if (claudeAcctCounts[label] > 1) r.account = `${label} on ${r.machine || 'this machine'}`;
      else if (claudeTotal > 1 && !r.account) r.account = label;
    }
    if (!seenClis.has('codex') && (list(lim?.codexAccounts).length > 0 || num(lim?.codex?.usedPct) || num(lim?.codex?.fiveHour?.usedPct))) {
      addCodex({ projects: [], cli: 'codex', title: cliNames.codex, names: [] });
    }
    if (!seenClis.has('antigravity') && lim?.antigravity && typeof lim.antigravity === 'object') {
      addAntigravity({ projects: [], cli: 'antigravity', title: cliNames.antigravity, names: [] });
    }
    if (lim?.billing === 'api') {
      const api = lim.api, capped = num(api?.limitUsd) && api.limitUsd > 0;
      rows.push({ title: 'API', cli: 'api', names: [], api, error: !api?.complete ? 'The Board could not price every request.' : null,
        uncapped: !capped && api?.complete && num(api.spentUsd),
        week: { pct: capped && num(api.spentUsd) ? api.spentUsd / api.limitUsd * 100 : null, reset: api?.resetsAt } });
    }
    rows.sort((a, b) => (CLI_ORDER[a.cli] ?? 9) - (CLI_ORDER[b.cli] ?? 9));
    return rows.map((r) => {
      if (!num(r.five?.pct) && !num(r.five?.mark)) delete r.five;
      const windows = [r.week, r.five].filter(Boolean);
      for (const w of windows) {
        w.hit = num(w.mark) && num(w.pct) && w.pct >= w.mark;
        w.full = num(w.pct) && w.pct >= 100;
      }
      const hit = windows.some((w) => w.hit);
      const guarded = windows.filter((w) => num(w.mark));
      const agUnread = r.cli === 'antigravity' && !windows.some((w) => num(w.pct));
      const status = hit ? ['Guard reached', 'bad'] : windows.some((w) => w.full) ? ['Limit reached', 'bad']
        : agUnread ? ['Not read', 'warn']
        : r.error ? ['Incomplete', 'warn']
        : r.uncapped ? ['No cap set', 'quiet']
        : guarded.some((w) => !num(w.pct)) ? ['Missing reading', 'warn']
        : guarded.length ? ['Safe', 'ok'] : windows.some((w) => num(w.pct)) ? ['Healthy', 'ok']
        : r.message ? ['No limits', 'quiet'] : ['Not reported', 'warn'];
      if (r.cli !== 'api' && !r.message && !num(r.week?.pct)) {
        if (!num(r.week?.mark)) delete r.week;
        if (!r.week && !r.five && !r.error) r.message = 'Not reported';
      }
      return { ...r, repo: r.projects?.join(', '), status };
    });
  }
  const METER_NAMES = { claude: 'Claude', codex: 'Codex', antigravity: 'Antigravity' };
  function weeklyMeters(machine, board, health, cards, only, seatOpts) {
    const rows = usageRows(machine, board, health, cards, only, seatOpts).filter((r) => Object.hasOwn(METER_NAMES, r.cli));
    const counts = {};
    for (const r of rows) counts[r.cli] = (counts[r.cli] || 0) + 1;
    return rows.map((r) => {
      const extra = counts[r.cli] > 1 ? (r.group || r.account) : null;
      const shortLabel = METER_NAMES[r.cli] + (extra ? ` (${extra})` : '');
      return {
        cli: r.cli, label: `${shortLabel} weekly limit used`, shortLabel,
        pct: num(r.week?.pct) ? Math.round(r.week.pct) : null,
        rawPct: num(r.week?.pct) ? r.week.pct : null,
        fiveHourPct: num(r.five?.pct) ? Math.round(r.five.pct) : null,
        resetsAt: r.week?.reset || null, fiveHourEnd: r.five?.reset || null,
        readAt: r.readAt || null, guard: r.cli === 'claude' && num(r.week?.mark) ? r.week.mark : null,
        error: r.error || null, account: r.account || null, group: r.group || null, names: r.names || [],
      };
    });
  }
  function usageSummary(machine, only, rows, cards = []) {
    const projects = list(machine?.projects).filter((p) => p?.repo && (!only || p.repo === only));
    const totals = only ? projects[0] : machine;
    const landed = projects.length && projects.every((p) => num(p.landedToday))
      ? projects.reduce((n, p) => n + p.landedToday, 0) : null;
    const split = projects.map((p) => `${num(p.used) ? p.used : 'Not reported'} ${p.repo}`).join(' · ');
    const picks = cards.filter((c) => (!only || c.repo === only) && Number.isFinite(Date.parse(c.pickedAt)));
    const pick = picks.reduce((at, c) => !at || Date.parse(c.pickedAt) > Date.parse(at) ? c.pickedAt : at, null);
    const readings = rows.filter((r) => r.uncapped || num(r.week?.pct) || num(r.five?.pct));
    const limits = readings.map((r) => r.uncapped ? `${r.title} ${r.status[0]}`
      : num(r.week?.pct) ? `${r.title} ${Math.round(r.week.pct)}%` : `${r.title} ${Math.round(r.five.pct)}% (5h)`);
    return { totals, landed, split, pick, quotas: readings.length, limits: limits.join(' · ') };
  }
  // The six steps of a card's track, in order: the Stages board's columns. Push is the terminus: a landed card waits
  // there for its push or for its issue to close.
  const STAGES = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
  // A card's step (the snapshot's step) when its track names no step in work: the column it is in.
  const BY_STEP = { brief: 'Build', build: 'Build', lint: 'Build', review: 'Review', fix: 'Fix', fit: 'Test', tests: 'Test', proof: 'Test', waiting: 'Land', landing: 'Land', push: 'Push', issue: 'Push' };
  // The column of card c: its track's step in work, else its failed step, else its step's; a landed card is in Push.
  function stageOf(c) {
    if (!c || typeof c !== 'object') return 'Build';
    const steps = c.track && typeof c.track === 'object' ? list(c.track.steps) : [];
    const at = (state) => steps.find((s) => s && s.state === state && STAGES.includes(s.name));
    const s = at('now') || at('failed');
    if (s) return s.name;
    if (c.landed === true) return 'Push';
    return Object.hasOwn(BY_STEP, c.step) ? BY_STEP[c.step] : 'Build';
  }
  // The Stages board: one column a step, [{name, cards}], each column's cards in the order given.
  const columns = (cards) => STAGES.map((name) => ({ name, cards: list(cards).filter((c) => c && typeof c === 'object' && stageOf(c) === name) }));
  // The Push column's boxes, one a project in scope (pushes: the belt part's, dashboard_panels.sh), in its order:
  // {repo, unpushed: [{ref, sha}] (the landed commits origin lacks; [] when all are pushed or none were read), suite:
  // [label, tone] | null, pr (the Landing PR's number) | null, run: {name, done, all, failed} | null, lastPushAt (when
  // the project last pushed, the time Health shows) | null}. A pushed card whose issue is still open is no unpushed commit.
  const SUITES = { running: ['Suite running', 'info'], passed: ['Suite green', 'ok'], flaky: ['Suite flaky', 'warn'] };
  function pushBoxes(pushes) {
    return list(pushes).filter((p) => p && typeof p.repo === 'string' && p.repo).map((p) => {
      const unpushed = list(p.unpushed).filter((u) => u && typeof u === 'object').map((u) => ({
        ref: num(u.issue) && u.issue > 0 ? `#${u.issue}` : (typeof u.name === 'string' && u.name) || String(u.card || ''),
        sha: typeof u.sha === 'string' ? u.sha.slice(0, 7) : '' }));
      const suite = typeof p.suite === 'string' && p.suite ? (SUITES[p.suite] || ['Suite red', 'bad']) : null;
      const pr = p.landingPr && Number.isInteger(p.landingPr.number) ? p.landingPr.number : null;
      const r = p.checkRun, run = r && num(r.done) && num(r.all) ? { name: typeof r.name === 'string' && r.name ? r.name : 'Check run', done: r.done, all: r.all, failed: num(r.failed) ? r.failed : 0 } : null;
      const lastPushAt = typeof p.lastPushAt === 'string' && !Number.isNaN(Date.parse(p.lastPushAt)) ? p.lastPushAt : null;
      return { repo: p.repo, unpushed, unknown: p.pushing?.unknown, suite, pr, run, lastPushAt };
    });
  }
  // How many follow-ups are queued and held in scope (followups: the belt part's, one a project, dashboard_panels.sh;
  // cards: the belt's), as the Board's Queue head counts them (DASH_FOLLOWUPS.followups, parts/app-followups.js), each
  // project on its own, as its issue numbers and card ids are its own: a card on the belt that the queue still lists is
  // not counted, nor one that a rule skips or that waits.
  function queuedFollowups(followups, cards) {
    return list(followups).filter((r) => r && typeof r.repo === 'string' && r.repo).reduce((n, r) => {
      const f = window.DASH_FOLLOWUPS.followups({ belt: list(cards).filter((c) => c && c.repo === r.repo), cards: r.cards, queue: r.queue });
      return n + f.next.length + f.held.length + f.issues.length;
    }, 0);
  }
  // What the rule Split large issues made of the card's issue (split {result, slices, filed, cards}): with the rule On,
  // the follow-ups it was split into (issues filed, or cards with no issue under Split parts); in shadow, how many
  // slices the judge would have made. null for a kept issue.
  function splitText(s) {
    if (!s || typeof s !== 'object' || s.result !== 'split') return null;
    const f = list(s.filed).filter(num).map((x) => `#${x}`);
    const parts = f.length ? f : list(s.cards).filter((x) => typeof x === 'string' && x);
    if (parts.length) return `Split into ${parts.join(', ')}`;
    return num(s.slices) ? `Would have split into ${s.slices}` : null;
  }
  // Why card c took a slot beyond the cap (its beyond: a main-red fix the loop started with the cap reached, or a card
  // Start now started), or null. Start now on a card with no issue names it by its card id, as `control now <card id>`
  // took it.
  function beyondText(c) {
    if (!c || typeof c.beyond !== 'string' || !c.beyond) return null;
    const byId = c.beyond === 'control now' && !(num(c.issue) && c.issue > 0) && typeof c.card === 'string' && c.card ? ` ${c.card}` : '';
    return `beyond the cap: ${c.beyond}${byId}`;
  }
  // What card c does while it waits behind the card it let land first (its gaveWay: that card's issue, or its name with
  // no issue; gaveWayFixing: it fixes its failed tests meanwhile), for the "Waiting behind" chip's hover; null when it
  // waits behind no card.
  function gaveWayTip(c) {
    const named = c && typeof c.gaveWay === 'string' && c.gaveWay.trim() !== '';
    if (!named && !(c && num(c.gaveWay))) return null;
    return `It let ${named ? c.gaveWay.replace(/`/g, '') : `#${c.gaveWay}`} land first. While it waits, it ${c.gaveWayFixing ? 'fixes its failed tests' : 'fits its change onto main'}.`;
  }
  // A card's last Done-when check (doneWhen {items, met}) as "met/items", or null with no check.
  function doneCount(d) {
    if (!d || typeof d !== 'object' || !num(d.items)) return null;
    return `${num(d.met) ? d.met : 0}/${d.items}`;
  }
  // The judge's full breakdown of a review (its judge, as the snapshot gives it): the four counts, a zero too, each
  // [label, count]. null for a review the judge did not read (ran not true) or with no judge recorded.
  function breakdown(j) {
    if (!j || typeof j !== 'object' || j.ran !== true) return null;
    const n = (k) => (num(j[k]) && j[k] > 0 ? j[k] : 0);
    return [['Accepted', n('accepted')], ['Declined', n('declined')], ['Outside', n('outside')], ['Self-heals', n('selfheals')]];
  }
  // The judge chips of a review (the Card Inspector's: parts/belt-reviews.js parts()), by breakdown label: the sort of the findings the chip lists (a finding's sort in
  // GET reviews), the chip's tone (kind: a card kind's colour, lk-<kind>, in place of a tone) and its list's heading.
  const JUDGE = {
    Accepted: { sort: 'accepted', tone: 'info', head: 'Accepted: the fix session must fix these' },
    Declined: { sort: 'declined', tone: 'quiet', head: 'Declined: not sent to the fix session' },
    Outside: { sort: 'outside', tone: 'quiet', kind: 'followup', head: 'Outside the change: real, but this card did not cause it' },
    'Self-heals': { sort: 'selfheals', tone: 'ok', head: "Self-heals: kept on the list for its area's batch card" },
  };
  // What came of a finding's fix, one of FIXES: sort, how the judge sorted it; answer, the next review's answer on it
  // ('holds' or another), or null; next, a next review exists; end, the fix loop ended on this review; running, the card
  // can still get a review. 'unsaid': a next review came that did not answer it.
  const FIXES = ['holds', 'came-back', 'not-fixed', 'outside', 'selfheals', 'waiting', 'declined', 'unsaid'];
  function fixOutcome({ sort, answer, next, end, running }) {
    if (sort === 'declined' || sort === 'outside' || sort === 'selfheals') return sort;
    if (answer === 'holds') return 'holds';
    if (typeof answer === 'string' && answer) return 'came-back';
    if (next) return 'unsaid';
    if (end) return 'not-fixed';
    return running ? 'waiting' : 'not-fixed';
  }
  // The Card Inspector's tabs, each [key, label]: Reviews with the card's count of reviews, Diff for the card's patch,
  // Done when with its check's count ("Done when (2/3)"), none with no check. A landed card whose details are not read
  // (unreadNote, panels/landed.js) has no count.
  function tabs(c) {
    const n = list(c && c.reviews).length, d = doneCount(c && c.doneWhen);
    return [['steps', 'Steps & Timeline'], ['reviews', c && c.unreadNote ? 'Reviews' : `Reviews (${n})`], ['diff', 'Diff'], ['donewhen', d ? `Done when (${d})` : 'Done when'], ['seats', 'Seats & Actions']];
  }
  // Source badges for GET /diff payloads (conveyor/lib/carddiff.sh): [label, chip tone].
  const DIFF_SOURCES = {
    worktree: ['Live worktree', 'info'],
    kept: ['Kept patch', 'warn'],
    landed: ['Landed commit', 'ok'],
    none: ['No diff', 'quiet'],
  };
  // Human byte size for a diff's totalBytes field, or a plan spec's bytes (digits: the decimals of a size in KiB).
  function diffBytes(n, digits = 0) {
    if (!num(n) || n < 0) return '0 B';
    return n >= 1024 ? `${(n / 1024).toFixed(digits)} KiB` : `${Math.round(n)} B`;
  }
  // Validate and summarize a GET /diff JSON payload as {source, label, tone, files, fileCount, added, removed,
  // truncated, totalBytes, diff, patchSha}, or null when the shape does not match carddiff.sh's contract.
  const PATCH_SHA_RE = /^[0-9a-f]{40,64}$/;
  function diffMeta(d) {
    if (!d || typeof d !== 'object' || typeof d.source !== 'string' || !Object.hasOwn(DIFF_SOURCES, d.source)) return null;
    if (typeof d.diff !== 'string' || !Array.isArray(d.files) || typeof d.truncated !== 'boolean' || !num(d.totalBytes) || d.totalBytes < 0) return null;
    let patchSha = '';
    if (d.patchSha !== undefined) {
      if (typeof d.patchSha !== 'string' || (d.patchSha !== '' && !PATCH_SHA_RE.test(d.patchSha))) return null;
      patchSha = d.patchSha;
    }
    const files = [];
    let added = 0, removed = 0;
    for (const f of d.files) {
      if (!f || typeof f !== 'object' || typeof f.path !== 'string' || !num(f.added) || f.added < 0 || !num(f.removed) || f.removed < 0) return null;
      files.push({ path: f.path, added: f.added, removed: f.removed });
      added += f.added;
      removed += f.removed;
    }
    const [label, tone] = DIFF_SOURCES[d.source];
    return { source: d.source, label, tone, files, fileCount: files.length, added, removed, truncated: d.truncated, totalBytes: d.totalBytes, diff: d.diff, patchSha };
  }
  // The chip before the step's on a card row while the card gets ready to land or is between steps (the track's
  // lastReview, track.jq): ["Review 3 passed", "ok"] for a review that passed; null for another verdict, no review or
  // odd data.
  function passedChip(t) {
    const r = t && typeof t === 'object' ? t.lastReview : null;
    return r && typeof r === 'object' && Number.isInteger(r.round) && r.round >= 1 && r.verdict === 'GO' ? [`Review ${r.round} passed`, 'ok'] : null;
  }
  // The chips on a card row in place of the step's while the card rebuilds or ports its change after a landing
  // conflict (the track's back, track.jq): [["Back to Build", "warn"], [<the reason>, "warn"]], each drawn with the
  // warning chip's own icon; null for a card that is not back in Build, or a back with no reason.
  function backChips(t) {
    const b = t && typeof t === 'object' ? t.back : null;
    return b && typeof b === 'object' && typeof b.reason === 'string' && b.reason ? [['Back to Build', 'warn'], [b.reason, 'warn']] : null;
  }
  // The words of a belt row of card c in step waiting (the pill of panels/belt.js doing()). A wait its track names
  // (track.jq's label of a Test or Land start line with waitFor: "waiting for the landing turn", "waiting for room under
  // the card cap", "waiting for the release") uses the track label. Old landing records can also have waits.on.
  // Otherwise it waits on a same-file card, and says which, with its state.
  function waitWords(c) {
    const o = c && typeof c === 'object' ? c : {};
    const l = o.track && typeof o.track === 'object' ? o.track.label : null;
    if (typeof l === 'string' && /^wait(?:ing|s) for \S/.test(l)) return l;
    const w = o.waitsOn && typeof o.waitsOn === 'object' ? o.waitsOn : {};
    return `waiting on ${typeof w.name === 'string' && w.name ? w.name : num(w.issue) ? `#${w.issue}` : 'a card'}${w.state ? ` (${w.state})` : ''}`;
  }
  // Whether card c's last test line was skipped and no Test run is in work since (testSkipped: the rule Skip the Test
  // step, or Test step at Off with 1 card, which still runs hidden tests). The card waits to
  // land. A Test step in work (now: a run after that skip, as when main moved and the rule changed) runs its tests.
  function testSkippedNow(c) {
    const t = c && typeof c === 'object' && c.track && typeof c.track === 'object' ? c.track : null;
    return !!c && c.testSkipped === true && !(t && list(t.steps)[3] && t.steps[3].state === 'now');
  }
  // What the row of card c says of its workflow on GitHub, as data: {before, since, after, url}; null for a card with
  // none. since: when the run started, drawn as a clock between the two texts, or null. A card that waits names the run
  // of its live record (live: DASH_WORKER.current(c)); a card in the fix of a failed run names what failed (githubFix).
  function githubLine(c, live) {
    const o = c && typeof c === 'object' ? c : {}, f = o.githubFix, off = 'uses no place on the belt';
    if (f) {
      const at = !f.job ? 'GitHub did not give the failed job' : `the job ${f.job} ${f.jobStep ? `stopped at "${f.jobStep}"` : 'failed'}`;
      return { before: `${f.workflow} failed: ${at}. A fix session has the log. Fix ${f.fixRound} of ${f.fixRounds}.`,
        since: null, after: '', url: f.url || '' };
    }
    if (o.step !== 'github') return null;
    const g = live && live.github;
    if (!g) return { before: 'The run on GitHub is not read yet', since: null, after: off, url: '' };
    if (!g.commit) return { before: `${g.workflow} waits for its turn on GitHub`, since: null, after: off, url: '' };
    const jobs = !g.url ? 'GitHub has not listed the run yet' : !g.jobs ? 'job count not read'
      : g.jobs.of === 0 ? 'no job started yet' : `${g.jobs.done} of ${g.jobs.of} ${g.jobs.of === 1 ? 'job' : 'jobs'} done`;
    return { before: `${g.workflow} on ${g.commit.slice(0, 7)}`, since: g.startedAt || null, after: `${jobs} · ${off}`, url: g.url || '' };
  }
  // What a belt row of card c says in place of a model, when its step runs none: lint or a proof run waiting for a slot
  // (its live action, testrun.sh), a card whose test was skipped, a step that runs tests, else no model. A card that
  // gets ready after a review (its Test or Land step running with ready, track.jq ready: the fit check, the lint, a
  // wait) runs no test, though its step can still read tests (rowsview.py x.at).
  function idleWords(c) {
    const o = c && typeof c === 'object' ? c : {};
    if (typeof o.live?.action === 'string' && o.live.action.startsWith('waiting for a test slot')) {
      if (o.step === 'lint') return o.live.action;
      if (o.step === 'proof') return 'waiting for a test slot';
    }
    if (testSkippedNow(o) && (o.step === 'tests' || o.step === 'landing')) return 'waiting to land';
    const ready = o.track && typeof o.track === 'object' && list(o.track.steps).some((s) => s && s.state === 'now' && s.ready === true);
    return (o.step === 'tests' && !ready) || o.step === 'proof' ? 'running tests' : 'no AI model in this step';
  }
  // The card of list cards that the Card Inspector, open on card shown, shows next: the one with its project and card
  // id, else a retry of it (a new card id of the same project whose earlier attempts hold shown's id), else null.
  function sameCard(cards, shown) {
    const xs = list(cards).filter((x) => x && typeof x === 'object'), s = shown && typeof shown === 'object' ? shown : {};
    return xs.find((x) => x.repo === s.repo && x.card === s.card)
      || xs.find((x) => x.repo === s.repo && list(x.earlier).some((e) => e && e.card === s.card)) || null;
  }
  // A beat for a later snapshot cannot date the cards still on the page.
  function confirmedRead(s, stream, alive) {
    if (!s || s.down || s.failed || s.building) return s;
    let at = s.at;
    for (const beat of [stream?.beats?.[s.repo], alive?.beats?.[s.repo]]) {
      if (beat && beat.readAt === s.at && Date.parse(beat.at) > Date.parse(at)) at = beat.at;
    }
    return at === s.at ? s : { ...s, at };
  }
  // The oldest read, {at, repo, building}. building: a summary build is why it is old, and it updates by itself. A read
  // from staleAt (ms) or before that is old for another reason comes first, as that one can need a restart.
  function oldestRead(snapshots, stream, alive, staleAt) {
    let oldest = null, other = null;
    for (const s of list(snapshots)) {
      const at = Date.parse(confirmedRead(s, stream, alive)?.at);
      if (!Number.isFinite(at)) return { at: null, repo: s?.repo };
      const read = { at, repo: snapshots.length > 1 ? s.repo : null, building: s.building === true && !s.down && !s.failed };
      if (!oldest || at < oldest.at) oldest = read;
      if (!read.building && (!other || at < other.at)) other = read;
    }
    return other && other.at <= staleAt ? other : oldest;
  }
  function ageLines(data, now, { stream, alive } = {}) {
    const old = list(data.snapshots).map((s) => confirmedRead(s, stream, alive)).filter((s) => now - Date.parse(s?.at) > 60000);
    return list(data.behind).filter((b) => !old.some((s) => s.repo === b.repo)).concat(old.map((s) => {
      const age = Math.floor((now - Date.parse(s.at)) / 60000);
      const why = s.down ? 'The live feed is down.' : s.building ? 'Conveyor is building the card summaries again.'
        : s.failed ? 'The last refresh failed.'
          : now - Date.parse(s.at) < s.every * 1000 ? 'The next refresh is not due yet.' : 'The next snapshot has not arrived.';
      return { repo: s.repo, at: s.at, notice: `${age} minute${age === 1 ? '' : 's'} old. ${why}` };
    }));
  }
  window.BELT_RULES = { cliNames, usageRows, weeklyMeters, usageSummary, oldestRead, ageLines, STAGES, FIXES, DIFF_SOURCES, stageOf, columns, pushBoxes, queuedFollowups, splitText, beyondText, gaveWayTip, doneCount, breakdown, JUDGE, fixOutcome, tabs, diffBytes, diffMeta, passedChip, backChips, waitWords, testSkippedNow, githubLine, idleWords, sameCard };
})();
