// SPDX-License-Identifier: Apache-2.0
// One project's Push & Checks summary and unpushed commits.
window.DASH_APP.part('board-push-view', ({ S, num, short, suiteSummary, pushResult }) => {
  const { h, chip, parse, since } = S.ctx;
  function commit(x) {
    const item = h('div', 'board-push-item'), title = h('strong'), id = num(x.issue);
    item.dataset.issue = String(x.issue);
    item.title = String(x.card || '');
    const line = h('div', 'push-commit');
    line.append(h('span', 'push-sha', short(x.sha).slice(0, 7) || 'SHA unknown'));
    if (id > 0) line.append(chip(`#${id}`, 'info'));
    line.append(window.DASH_APP.text.fill(title, x.title || x.name || x.card || 'Title unknown', null, new Set(), 'declined'));
    const age = h('span', 'push-sub');
    age.append(parse(x.since) === null ? 'Age unknown' : since(x.since, ' ago'));
    item.append(line, age);
    return item;
  }
  function tile(label, value, sub) {
    const box = h('div', 'push-tile'), val = h('div', 'push-val');
    val.append(value);
    box.append(h('div', 'push-label', label), val);
    if (Array.isArray(sub)) {
      if (sub.length) {
        const line = h('div', 'push-sub');
        sub.forEach((part) => line.append(part));
        box.append(line);
      }
    } else if (sub) box.append(window.DASH_APP.text.fill(h('div', 'push-sub'), sub, null, new Set(), 'declined'));
    return box;
  }
  const states = new Map([['passed', 'ok'], ['failed', 'bad'], ['running', 'info'], ['reused', 'purple'], ['queued', 'quiet']]);
  function laneChip(state, label = state) {
    const tone = states.get(state);
    return tone === 'purple' ? h('span', 'chip chip-purple', label) : chip(label, tone);
  }
  function progress(r) {
    const counts = h('div', 'board-split');
    const segments = Array.from(states, ([state, tone]) => {
      const n = num(r.counts?.[state]) ?? 0, label = `${n} ${state}`;
      if (state !== 'reused' || n) counts.append(laneChip(state, label));
      return [`check-${tone}`, n, label];
    });
    if (!segments.some(([, n]) => n)) return [counts];
    const { segbar } = window.DASH_APP.use('metrics-spark');
    return [segbar(S.ctx, segments, segments.map(([, , label]) => label).join(', ')), counts];
  }
  function oldestSince(un) {
    let best = null, bestMs = Infinity;
    for (const x of un || []) {
      const ms = x && parse(x.since);
      if (ms !== null && ms < bestMs) { bestMs = ms; best = x.since; }
    }
    return best;
  }
  function pushTile(d) {
    const p = d.pushing && typeof d.pushing === 'object' ? d.pushing : null;
    const l = d.pushLast && typeof d.pushLast === 'object' ? d.pushLast : null;
    if (p?.unknown) return tile('Last push', 'Unknown', p.unknown);
    if (p) {
      const sub = [];
      const at = typeof p.started === 'string' ? p.started : p.since;
      if (parse(at) !== null) sub.push(since(at, ' ago'));
      const ahead = num(p.ahead);
      if (ahead !== null && ahead > 0) sub.push(...(sub.length ? [', '] : []), `${ahead} ${ahead === 1 ? 'commit' : 'commits'} ahead`);
      return tile('Last push', p.stale === true ? 'Stale' : 'Running', sub);
    }
    if (!l) return tile('Last push', 'None', 'No push yet');
    if (pushResult(l) === 'unknown') return tile('Last push', 'Unknown', l.unknown);
    if (l.started === false) return tile('Last push', 'None', typeof l.why === 'string' && l.why ? l.why : 'Started no push');
    const sub = [];
    if (parse(l.time) !== null) sub.push(since(l.time, ' ago'));
    if (l.ok !== true && typeof l.check === 'string' && l.check) sub.push(...(sub.length ? [', '] : []), `${l.check} failed`);
    return tile('Last push', { passed: 'Passed', stopped: 'Stopped', failed: 'Failed' }[pushResult(l)], sub);
  }
  function tiles(d, un, f, rel, newest, _r, merge) {
    const strip = h('div', 'push-tiles'), pr = d.landingPr;
    const link = merge && merge.querySelector('a').cloneNode(true);
    if (link) {
      link.className = 'push-sha';
      if (link.href) link.append(' ↗');
    }
    const waitingSub = [];
    const oldest = un && un.length ? oldestSince(un) : null;
    if (oldest) waitingSub.push('Oldest landed ', since(oldest, ' ago'));
    else if (un && !un.length) waitingSub.push('Nothing waiting');
    const ahead = num(d.ahead ?? d.pushing?.ahead);
    if (un && ahead !== null && ahead > 0 && ahead !== un.length) {
      waitingSub.push(...(waitingSub.length ? [', '] : []), `${ahead} ${ahead === 1 ? 'commit' : 'commits'} ahead`);
    }
    const [label, , sub] = suiteSummary(f, rel, newest);
    const cards = num(pr?.cards);
    const prSub = link ? (pr.merge?.result === 'refused' ? 'Merge refused' : cards !== null ? `${cards} landed ${cards === 1 ? 'card' : 'cards'}` : '') : 'Nothing to merge';
    strip.append(
      tile('Waiting for a push', un === null ? 'Unknown' : `${un.length} ${un.length === 1 ? 'card' : 'cards'}`, waitingSub),
      pushTile(d),
      tile('Last full test run', label, sub),
      tile('Landing pull request', link || 'None', prSub),
    );
    return strip;
  }
  const RED_SHOWN = 5;
  // The red files of a release's red run (wholeResult): at most RED_SHOWN, then "and N more". [] when none.
  // Unflagged rows without alone label the list with the flaky count.
  function redFiles({ files, unclear, flaky }) {
    if (!files.length) return [];
    const p = h('p', 'board-from', unclear ? `Listed files (${flaky} flaky): ` : 'Red files: ');
    p.dataset.figure = 'release-red';
    files.slice(0, RED_SHOWN).forEach((x, i) => p.append(...(i ? [', '] : []), h('code', null, x)));
    if (files.length > RED_SHOWN) p.append(`, and ${files.length - RED_SHOWN} more`);
    return [p];
  }
  // A link to Live Floor's Release view of the project drawn, or to the Release panel on a page with no shell.
  function releaseLink(repo) {
    const a = h('a', 'board-push-item', 'Open the Release panel'), CT = window.CT_SHELL;
    a.dataset.figure = 'release-link'; if (!CT) { a.href = '#panel-release'; return a; }
    const u = new URL(CT.addressOf(window.location.href, 'live', 'release'));
    if (typeof repo === 'string' && repo) {
      u.searchParams.set('repo', repo);
      if (u.searchParams.get('project') && u.searchParams.get('project') !== repo) u.searchParams.set('project', repo);
    }
    a.href = u.toString();
    a.addEventListener('click', (e) => {
      if (e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
      e.preventDefault();
      window.history.pushState(null, '', e.currentTarget.href);
      window.dispatchEvent(new window.PopStateEvent('popstate'));
    });
    return a;
  }
  const { httpsUrl, sha7, ciNames, redNames, runButton, commitChecksUrl: sharedCommitChecksUrl } = window.DASH_REMOTE_CI;
  const appendCodes = (el, list) => list.forEach((n, i) => { if (i) el.append(', '); el.append(h('code', null, n)); });
  function unpushedCount(d, ci) {
    const n = num(ci.unpushed);
    if (n !== null && n >= 0) return n;
    return Array.isArray(d.unpushed) ? d.unpushed.length : 0;
  }
  const commitChecksUrl = (d, ci) => sharedCommitChecksUrl(d.repoUrl || d.url, ci);
  function ciLink(label, href, onClick) {
    if (!href && !onClick) return null;
    const a = h('a', 'ci-link', label);
    a.href = href || '#rules-remote-checks';
    if (onClick) {
      a.addEventListener('click', (e) => {
        if (e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
        e.preventDefault();
        onClick();
      });
    } else {
      a.target = '_blank';
      a.rel = 'noopener';
    }
    return a;
  }
  function appendUnpushed(detail, count) {
    if (count > 0) detail.append(` ${count} landed ${count === 1 ? 'commit is' : 'commits are'} not pushed yet.`);
  }
  // Validate an accepted identical-tree landing parent on a merge commit with missing exact-SHA checks.
  function validLandingParent(ci) {
    const lp = ci && ci.mode === 'on' && ci.state === 'missing' && ci.landingParent && typeof ci.landingParent === 'object' ? ci.landingParent : null;
    return lp && lp.state === 'green' && lp.identicalTree === true && sha7(lp.sha) ? lp : null;
  }
  function appendCiCheckLead(el, names, verbOne, verbMany, fallback) {
    if (names.length) { appendCodes(el, names); el.append(names.length === 1 ? verbOne : verbMany); }
    else el.append(fallback);
  }
  // Compact Remote checks strip for Push & Checks (inside [data-push="merge"] or [data-push="ci"])
  // and Release (opts.context: 'release-prep' or 'release').
  // Returns null when remoteCi is absent or unconfigured; older snapshots without remoteCi yield Unknown.
  function remoteCiStrip(d, opts = {}) {
    const ci = d && d.remoteCi && typeof d.remoteCi === 'object' ? d.remoteCi : null;
    if (!ci || ci.mode === 'unconfigured') return null;
    const inline = globalThis.DASH_GITHUB_RUNS.pushInline(ci, undefined, d.repoUrl || d.url);
    const context = opts && typeof opts.context === 'string' ? opts.context : '';
    const isRelease = context === 'release' || context === 'release-prep';
    const strip = h('div', 'ci-strip'), detail = h('span', 'ci-detail');
    const title = h('span', 'ci-title', 'Remote checks');
    const s = inline ? inline.sha : sha7(ci.sha), names = inline ? inline.names : ciNames(ci), waiting = isRelease ? 0 : unpushedCount(d, ci), fill = window.DASH_APP.text.fill;
    const lp = context === 'release' ? validLandingParent(ci) : null;
    let label = 'Unknown', tone = 'warn', key = 'unknown', link = null;
    if (lp) {
      key = 'green'; label = 'Passed'; tone = 'ok';
      if (names.length) appendCodes(detail, names); else detail.append('Checks');
      detail.append(' passed on landing parent ', h('code', null, sha7(lp.sha)));
      if (s) detail.append(' (identical tree to merge commit ', h('code', null, s), ')');
      detail.append('.');
      const lu = httpsUrl(lp.url);
      if (lu) link = ciLink('View run', lu);
    } else if (ci.mode === 'off') {
      key = 'local'; label = 'Off (local only)'; tone = 'quiet';
      detail.append('Remote checks are off on this machine. Idle merge and Release use local tests only.');
      const href = S.ctx.panelHref ? S.ctx.panelHref('rules', { view: 'rules', group: 'landing', repo: d.repo }) : '#rules-remote-checks';
      link = ciLink('Change in Rules', href, () => {
        if (S.ctx.setTab) S.ctx.setTab('rules', true, { view: 'rules', group: 'landing', repo: d.repo });
      });
    } else if (ci.mode !== 'on' || ci.state === 'unknown') {
      key = 'unknown'; label = 'Unknown'; tone = 'warn';
      fill(detail, ci.reason || 'Remote check status is unavailable.', null, new Set(), 'declined');
      const u = httpsUrl(ci.url);
      if (u) link = ciLink('Open commit checks', u);
    } else if (ci.state === 'none') {
      key = 'none'; label = 'No push yet'; tone = 'quiet';
      detail.append('Push a commit to read ');
      if (names.length) appendCodes(detail, names); else detail.append('remote checks');
      detail.append(' on GitHub.');
    } else if (ci.state === 'pending') {
      key = 'pending'; label = 'Running'; tone = 'info';
      appendCiCheckLead(detail, names, ' is', ' are', 'Checks are');
      detail.append(' running');
      if (s) detail.append(' on ', h('code', null, s));
      detail.append(context === 'release-prep'
        ? '. Wait for checks to pass, or run Release prep alone.'
        : context === 'release'
          ? '. Release waits until checks pass.'
          : '. Idle merge waits until checks pass.');
      appendUnpushed(detail, waiting);
      const u = httpsUrl(ci.url);
      if (u) link = ciLink('View run', u);
      else if (isRelease && !ci.url) { const cu = commitChecksUrl(d, ci); if (cu) link = ciLink('Open commit checks', cu); }
    } else if (ci.state === 'red') {
      key = 'red'; label = 'Failed'; tone = 'bad';
      const red = isRelease || !s ? [] : redNames(ci);
      if (red.length) {
        // Push & Checks: the chip names the check that failed, and the text the push and its landed cards.
        label = red.length === 1 ? `${red[0]} failed` : `${red.length} checks failed`;
        detail.append('On the last push, ', h('code', null, s));
        if (num(ci.cards) > 0) detail.append(`, with ${ci.cards} landed ${ci.cards === 1 ? 'card' : 'cards'}`);
        if (red.length > 1) { detail.append('. Failed: '); appendCodes(detail, red); }
      } else {
        if (names.length) appendCodes(detail, names); else detail.append('Checks');
        detail.append(' failed');
        if (s) detail.append(' on ', h('code', null, s));
      }
      detail.append(context === 'release-prep'
        ? '. Fix the failure, or turn Checks after a push off in Rules to release with the local suite only.'
        : '. Idle merge and Release wait for a green commit.');
      appendUnpushed(detail, waiting);
      const u = httpsUrl(ci.url);
      if (u) link = isRelease ? ciLink('View failed run', u) : runButton(h, 'View failed run', u);
      else if (!ci.url || !isRelease) { const cu = commitChecksUrl(d, ci); if (cu) link = ciLink('Open commit checks', cu); }
    } else if (ci.state === 'green') {
      key = 'green'; label = 'Passed'; tone = 'ok';
      detail.append('Passed on last push');
      if (s) detail.append(' ', h('code', null, s));
      if (names.length) { detail.append(' ('); appendCodes(detail, names); detail.append(')'); }
      detail.append('.');
      appendUnpushed(detail, waiting);
      const u = httpsUrl(ci.url);
      if (u) link = ciLink('View run', u);
    } else if (ci.state === 'missing') {
      key = 'missing'; label = 'Missing'; tone = 'warn';
      appendCiCheckLead(detail, names, ' has', ' have', 'Checks have');
      detail.append(' not reported');
      if (s) detail.append(' on ', h('code', null, s));
      detail.append('. Check the workflow trigger or check name.');
      appendUnpushed(detail, waiting);
      const cu = commitChecksUrl(d, ci);
      if (cu) link = ciLink('Open commit checks', cu);
    } else if (ci.state === 'unavailable') {
      key = 'unavailable'; label = 'Unavailable'; tone = 'warn';
      detail.append('Could not read checks');
      if (s) detail.append(' on ', h('code', null, s));
      if (typeof ci.reason === 'string' && ci.reason) {
        detail.append(' (');
        fill(detail, ci.reason, null, new Set(), 'declined');
        detail.append(')');
      }
      detail.append('.');
      appendUnpushed(detail, waiting);
      const cu = commitChecksUrl(d, ci);
      if (cu) link = ciLink('Open commit checks', cu);
    }
    strip.dataset.ci = key;
    strip.append(title, ...(isRelease ? [chip(label, tone), detail] : [detail, chip(label, tone)]));
    if (link) strip.append(link);
    return strip;
  }
  // Under the strip of d's failed checks, a row Repair for each (DASH_REMOTE_CI.repairRows). Open the card opens the fix
  // card's Inspector while it is on the belt, else its row on the Board, where a queued or held card is (revealCard: of
  // parts/board-push.js). The Board has no row for a queued card that pick passes over (unlisted), so no button.
  function repairStrips(d, revealCard) {
    const app = window.DASH_APP, belt = (app.partData('belt')?.cards || []).filter((c) => c.repo === d.repo && !c.landed);
    const onBelt = (id) => belt.find((c) => c.card === id || c.entry === id);
    const queued = (id) => (Array.isArray(d.cards) ? d.cards : []).find((x) => x && x.card === id);
    const cardOf = (id) => {
      const c = onBelt(id), q = c ? null : queued(id);
      if (c) return { title: c.title || '', chip: [].concat(app.beltCard.doing(c, S.ctx))[0], tone: c.githubFix ? 'warn' : 'info' };
      return q ? { title: q.title || '', chip: q.held ? 'Held' : 'Queued', tone: q.held ? 'warn' : 'info', unlisted: !q.held && !window.DASH_FOLLOWUPS.ready(q) } : null;
    };
    const inline = globalThis.DASH_GITHUB_RUNS.pushInline(d.remoteCi, cardOf, d.repoUrl || d.url);
    const rows = inline ? inline.repair : [];
    return rows.map((x) => {
      const strip = h('div', 'ci-strip ci-repair');
      strip.dataset.check = x.name;
      strip.append(h('span', 'ci-title', 'Repair'), app.text.fill(h('span', 'ci-detail'), x.text, null, new Set(), 'title'), chip(x.chip, x.tone));
      if (!x.card) return strip;
      const open = h('button', 'btn btn-quiet', 'Open the card');
      open.type = 'button';
      open.dataset.act = 'open-fix-card';
      open.dataset.focus = `repair:${d.repo}:${x.name}`;
      open.addEventListener('click', () => {
        const c = onBelt(x.card), col = queued(x.card)?.held ? 'held' : 'queue';
        if (c) { app.beltCard.inspect(S.ctx, c, open); return; }
        S.ctx.setTab('overview', true, { view: 'board', repo: d.repo });
        revealCard(x.card, col, 'card');
      });
      strip.append(open);
      return strip;
    });
  }
  // The remote checks of Push & Checks, in the order drawn: the heading Last push while a check failed, the strip and the
  // rows Repair (revealCard: repairStrips()); [] with no strip.
  function remoteCiRows(d, revealCard) {
    const strip = remoteCiStrip(d);
    return strip ? [...(strip.dataset.ci === 'red' ? [h('h3', 'ci-head', 'Last push')] : []), strip, ...repairStrips(d, revealCard)] : [];
  }
  // Inline stop or waiting note for Release Step 2 ('prep-red', 'prep-pending') and Step 3 ('candidate-pending').
  function releaseCiNote(ci, kind) {
    if (!ci || typeof ci !== 'object') return null;
    const isRed = kind === 'prep-red', note = h('div', isRed ? 'bad-note' : 'info-note');
    const names = ciNames(ci), s = sha7(ci.sha);
    note.dataset.ciNote = kind;
    note.append(kind === 'candidate-pending' ? 'Not released. ' : 'Release prep stopped before running the suite. ');
    note.append(names.length === 1 ? 'Remote check ' : 'Remote checks ');
    if (names.length) appendCodes(note, names); else note.append('status');
    note.append(isRed ? ' failed' : names.length === 1 ? ' is still running' : ' are still running');
    if (s) note.append(' on ', h('code', null, s));
    note.append(kind === 'candidate-pending' ? '. Pause picks, wait for the checks to pass, then release again.' : '.');
    return note;
  }
  const MERGE_WARN_LEAD = {
    red: 'Checks failed',
    pending: 'Checks are still running',
    missing: 'Checks are missing',
    unavailable: 'Checks are unavailable',
  };
  // Inline warning shown when manual Merge PR is armed on a non-green remote check result.
  function mergeWarnNote(d) {
    const ci = d && d.remoteCi && typeof d.remoteCi === 'object' ? d.remoteCi : null;
    if (!ci || ci.mode !== 'on' || !Object.hasOwn(MERGE_WARN_LEAD, ci.state)) return null;
    const note = h('div', 'warn-note'), s = sha7(ci.sha);
    note.dataset.ciWarn = ci.state;
    note.append(MERGE_WARN_LEAD[ci.state]);
    if (s) note.append(' on ', h('code', null, s));
    note.append(`. You can still merge if GitHub allows it. ${window.DASH_REMOTE_CI.REQUIRED_NOTE}`);
    return note;
  }
  return { tiles, commit, progress, laneChip, redFiles, releaseLink, remoteCiStrip, remoteCiRows, mergeWarnNote, validLandingParent, releaseCiNote };
});
