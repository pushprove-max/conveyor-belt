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
    if (sub) box.append(window.DASH_APP.text.fill(h('div', 'push-sub'), sub, null, new Set(), 'declined'));
    return box;
  }
  function check(r) {
    if (!r || r.error) return tile('Check Run', r ? 'Error' : 'None', r?.error);
    const eta = r.ended == null && num(r.leftSec) !== null ? `~${S.ctx.took(r.leftSec)} ETA` : '';
    const sha = r.sha ? `SHA ${short(r.sha).slice(0, 7)}` : '';
    return tile(`Check Run ${r.name || ''}`, `${num(r.done) ?? '?'} / ${num(r.all) ?? '?'}`, [eta, sha].filter(Boolean).join(' · '));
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
  function tiles(d, un, f, rel, newest, r, merge) {
    const strip = h('div', 'push-tiles'), pr = d.landingPr;
    const link = merge && merge.querySelector('a').cloneNode(true);
    if (link) {
      link.className = 'push-sha';
      if (link.href) link.append(' ↗');
    }
    const [label, tone, sub] = suiteSummary(f, rel, newest);
    const ahead = num((d.pushing ?? d.pushLast)?.ahead);
    strip.append(tile('Unpushed Commits', ahead === null ? 'Unknown' : String(ahead),
      un ? `${d.repo} · ${un.length} landed ${un.length === 1 ? 'card' : 'cards'}` : d.repo),
      tile('Suite Status', tone ? chip(label, tone) : label, sub), check(r),
      tile('Landing PR', link || 'None', link && pr.merge?.result === 'refused' ? 'Merge refused' : ''));
    return strip;
  }
  return { tiles, commit, progress, laneChip };
});
