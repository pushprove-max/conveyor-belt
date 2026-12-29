// SPDX-License-Identifier: Apache-2.0
// Earlier runs under the newest result. Keep the fold open across updates to this project.
window.DASH_APP.part('board-runs', ({ S, short, num, byOf, foldOpen }) => {
  return (repo, runs) => {
    const h = S.ctx.h, key = `${repo}:earlier-runs`;
    const det = h('details', 'board-push-fold board-push-earlier');
    det.dataset.figure = 'earlier-runs';
    det.open = foldOpen(key, (y) => y.dataset.figure === 'earlier-runs');
    det.addEventListener('toggle', (e) => {
      if (e.currentTarget.open) S.casesOpen.add(key);
      else S.casesOpen.delete(key);
    });
    const table = h('table', 'board-runs'), header = table.createTHead().insertRow();
    for (const title of ['SHA', 'Result', 'Started', 'Files', 'Duration', 'Age']) header.append(h('th', null, title));
    const body = table.createTBody();
    for (const r of runs) {
      const state = String(r.state || ''), sec = num(r.sec), row = body.insertRow();
      row.className = 'board-push-run';
      const sha = row.insertCell(), result = row.insertCell(), start = row.insertCell();
      sha.append(h('code', null, short(r.sha)));
      result.append(S.ctx.chip(state, state === 'passed' ? 'ok' : 'warn'));
      if (num(r.flaky) > 0 && state !== 'flaky') result.append(S.ctx.chip(`${r.flaky} flaky`, 'warn'));
      start.append(byOf(r));
      const files = row.insertCell(), duration = row.insertCell(), age = row.insertCell();
      const counts = [num(r.done) !== null ? `${r.done} done` : '', num(r.failed) !== null ? `${r.failed} failed` : ''].filter(Boolean);
      files.append(counts.length ? counts.join(', ') : '—');
      duration.append(sec > 0 ? S.ctx.dur(sec) : '—');
      age.className = 'board-push-age';
      if (S.ctx.parse(r.time) !== null) age.append(S.ctx.since(r.time, ' ago'));
    }
    det.append(h('summary', null, `Earlier runs (${runs.length}) ›`), table);
    return det;
  };
});
