// SPDX-License-Identifier: Apache-2.0
// One project's Push & Checks summary and unpushed commits.
window.DASH_APP.part('board-push-view', ({ S, num, short, suiteSummary }) => {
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
    if (l.started === false) return tile('Last push', 'None', typeof l.why === 'string' && l.why ? l.why : 'Started no push');
    const sub = [];
    if (parse(l.time) !== null) sub.push(since(l.time, ' ago'));
    if (l.ok !== true && typeof l.check === 'string' && l.check) sub.push(...(sub.length ? [', '] : []), `${l.check} failed`);
    return tile('Last push', l.ok === true ? 'Passed' : 'Failed', sub);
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
  return { tiles, commit, progress, laneChip, redFiles, releaseLink };
});
