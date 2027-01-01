// SPDX-License-Identifier: Apache-2.0
window.DASH_APP.part('tests-patterns-radar', ({ S, obj, num, filled, plural, list, verify, button, draw }) => {
  // Escalation radar: the self-heals moved up to harm before, by area, file and family (the dossier's escalationRadar).
  function radarPart(sh, repo, pk) {
    const h = S.ctx.h, ul = h('ul', 'tests-list tests-patterns-radar'), r = obj(sh && sh.escalationRadar), n = r ? num(r.count) : null;
    ul.dataset.item = 'triage:radar';
    const head = filled('li', 'board-label', 'Escalation Radar', repo), grid = h('li', 'vfy-radar');
    ul.append(head);
    if (!n) { ul.append(filled('li', 'board-from', 'No self-heal was moved up to harm before.', repo)); return ul; }
    head.append(S.ctx.chip(`${n} moved to harm`, 'bad'));
    ul.append(filled('li', 'board-from', `${plural(n, 'self-heal was', 'self-heals were')} moved up to harm before. The scan puts the patterns of these places first.`, repo));
    ul.append(grid);
    let long = false;
    [['areas', 'area', 'Areas'], ['files', 'file', 'Files'], ['families', 'family', 'Families']].forEach(([k, f, words]) => {
      const xs = list(r[k]).filter((x) => obj(x) && typeof x[f] === 'string' && num(x.count) !== null);
      const col = h('div', 'tests-patterns-radar-row');
      col.dataset.item = `radar:${k}`;
      const bars = verify().radarBarsEl(xs.map((x) => ({ label: `\`${x[f]}\``, count: x.count })));
      if (xs.length > 6) long = true;
      if (!pk.radarAll) Array.from(bars.children).slice(6).forEach((row) => row.remove());
      const title = h('span', 'board-label', `Top ${words}`);
      title.append(h('span', 'vfy-utility', String(xs.length)));
      col.append(title, bars);
      grid.append(col);
    });
    if (long) head.append(' ', button(pk.radarAll ? 'Show top 6' : 'Show all', 'btn-quiet', 'pattern-radar', null, () => {
      pk.radarAll = !pk.radarAll;
      draw();
    }));
    return ul;
  }
  return radarPart;
});
