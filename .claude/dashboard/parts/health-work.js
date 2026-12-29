// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  // Work now: what keeps the Conveyor host busy now, as the page server reads it (GET work: `conveyor.sh work` of each
  // record): the busy processes by card and step, the heaviest first, a closed card's marked left over with the command
  // that stops them, then the busy work no card owns. Read when the owner first opens it and on "Read again", never with
  // the live feed; what was read, and whether it is open, are kept here through the panel's redraws (d: the panel's data).
  const healthWork = { open: false, busy: false, data: null, error: null };
  function healthWorkView(ctx, d) {
    const all = (ctx.unfiltered && ctx.unfiltered()) || d, h = ctx.h, w = healthWork, records = (all && Array.isArray(all.records) ? all.records : []).filter((r) => r && typeof r === 'object'); // the whole host's records (ctx.unfiltered), as GET work's: with Show at one project, d holds its record alone, which the one-record rule below gave another project's busy card
    const recordOf = (project) => records.find((r) => r.repo === project) || (records.length === 1 ? records[0] : null); // a busy card's project's Health record: the one of its name, else a Board of one project's one record (a host file with no records names it "project", the engine by its checkout's folder)
    const read = () => {
      if (w.busy) return;
      w.busy = true; w.error = null;
      ctx.redraw();
      window.fetch('work').then((r) => (r.ok ? r.json() : r.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${r.status}`)))))
        .then((x) => { w.data = x && typeof x === 'object' ? x : null; }, (e) => { w.error = e && e.message ? e.message : 'no answer'; w.data = null; })
        .then(() => { w.busy = false; ctx.redraw(); });
    };
    const det = h('details', 'work-now');
    det.open = w.open;
    det.addEventListener('toggle', ({ currentTarget }) => {
      if (!currentTarget.isConnected || w.open === currentTarget.open) return;
      w.open = currentTarget.open;
      if (w.open && !w.data && !w.error) read();
      else ctx.redraw();
    });
    det.append(h('summary', null, 'Work now'));
    const pct = (n) => `${Number(n) || 0}% of a core`;
    const procs = (list) => {
      const ul = h('ul', 'work-procs');
      // Each keyed by its process id: the panel is drawn in place (ctx.patch), each process's line the node it is.
      (Array.isArray(list) ? list : []).forEach((x) => { const li = h('li', null, `${pct(x.cpu)}  ${x.pid}  ${String(x.command || '')}`); li.dataset.key = `pid:${x.pid}`; ul.append(li); });
      return ul;
    };
    if (w.busy) det.append(h('p', 'work-state', 'Reading what keeps the machine busy…'));
    else if (w.error) det.append(h('p', 'work-state', `The Board could not read the work now: ${w.error}`));
    else if (w.data) {
      const groups = Array.isArray(w.data.groups) ? w.data.groups : [], other = Array.isArray(w.data.other) ? w.data.other : [];
      if (!groups.length && !other.length) det.append(h('p', 'work-state', 'Nothing is busy.'));
      groups.forEach((g) => {
        const div = h('div', g.closed ? 'work-group work-left' : 'work-group');
        const head = h('p', 'work-head fact-row'), repo = ctx.text.repoOf(recordOf(g.project)); // as parts (ctx.text): its issue (a link to issueUrl, falling back to repoUrl; else card id), its step (or left-over work) a chip, its CPU a measure
        const issueItem = g.issue ? g : { name: String(g.card || '') };
        head.append(ctx.text.named(g.issue ? 'issue' : 'card', ctx.text.issueLabel(issueItem), ctx.text.issueHref(issueItem, repo)), h('span', null, `(${g.project})`), g.closed ? ctx.chip('closed: left over', 'warn') : ctx.chip(`${g.step || 'unknown'} step`, 'info'), ctx.text.measure('CPU', pct(g.cpu))); div.append(head, procs(g.processes));
        if (g.stop) { const p = h('p', 'work-stop', 'Stop them: '); p.append(h('code', null, g.stop), ctx.rawButton(g.stop, 'Copy command', 'btn-xs')); div.append(p); }
        det.append(div);
      });
      if (other.length) { const div = h('div', 'work-group work-other'); div.append(h('p', 'work-head', 'No card owns'), procs(other)); det.append(div); }
    }
    const again = h('button', 'btn btn-quiet', 'Read again');
    again.type = 'button';
    again.disabled = w.busy;
    again.addEventListener('click', read);
    det.append(again);
    return det;
  }
  window.DASH_APP.part('health-work', () => ({ view: healthWorkView }));
})();
