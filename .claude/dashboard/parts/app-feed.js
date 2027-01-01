// SPDX-License-Identifier: Apache-2.0
// A panel's draw, Customize's choices, the head line's tiles, the machine head, the overlays, the data refresh (data.js
// and the live feed). Part of app.js, which hands it `app` (its names, and its state
// through getters and setters) as it loads (DASH_APP.core); boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, ALIVE_MS, CLOCKS, DATES, DENSITIES, NOTHING, STALE_MS, THEMES, ago, answerer, arrange, askParts, skeleton, waiting, keepAsked, panelUpdated, lacks, feedAsk,
    arrangeSoon, attention, byId, change, chip, closeTip, counter, depPicked, depRef, details, doc, drawTabs,
    dropHeld, faultsChanged, hold, holdArrange, goLogin, h, histDue, icon, idsOf, issueLink, lay, modules, money, motion, namesKey, now,
    num, olderShown, panels, param, params, parse, partOf, pausedSaid, post, project, projectOnly, projectSort,
    readHistory, refusal, remote, restartHere, retitle, retryText, say, setAttr, setData, setHidden, setProject,
    setProjectSort, setTab, setText, pickBlock, pickKey, shownData, since, sinceMs, stamp, stateBlock, submitter, tabOf, textParts, tip, uncounted, undoLine, unread, when, withOlder;
  const bindNames = () => ({ ALIVE_MS, CLOCKS, DATES, DENSITIES, NOTHING, STALE_MS, THEMES, ago, answerer, askParts, skeleton, waiting, keepAsked, panelUpdated, lacks, feedAsk,
    arrange, arrangeSoon, attention, byId, change, chip, closeTip, counter, depPicked, depRef, details, doc,
    drawTabs, dropHeld, faultsChanged, hold, holdArrange, goLogin, h, histDue, icon, idsOf, issueLink, lay, modules, money, motion,
    namesKey, now, num, olderShown, panels, param, params, parse, partOf, pausedSaid, post, project, projectOnly,
    projectSort, readHistory, refusal, remote, restartHere, retitle, retryText, say, setAttr, setData, setHidden,
    setProject, setProjectSort, setTab, setText, pickBlock, pickKey, shownData, since, sinceMs, stamp, stateBlock, submitter, tabOf, textParts, tip, uncounted, undoLine, unread, when,
    withOlder } = app);
  // True when panel p was drawn last from this same part: a panel with same() is then told it came again (draw).
  // stale: p was deferred while collapsed or hidden by data-ct-off (defer took its head's actions out), so even the same part draws it.
  function drawnFrom(p, part, stale) {
    // A panel with older entries asks for the history when due. A change to the history or its error draws
    // the panel again in place, so ctx.list keeps the rows that did not change.
    if (typeof p.mod.older === 'function' && histDue() && olderShown()) readHistory();
    const older = typeof p.mod.older === 'function' && p.hist !== app.histVer;
    p.hist = app.histVer;
    // The model names (modelName), project choice (pickKey) and waiting state (waiting: a same-rev snapshot after a
    // project switch leaves loading) are part of what a panel shows: any change draws it again, whole.
    // The part drawn, and each part the panel reads (reads, panel()), is known by its rev from the live feed (revOf); one with none (data.js) by its text.
    const wait = waiting(p.mod), waitKey = wait ? `|wait:${wait.failed || ''}` : '';
    const names = namesKey() + pickKey(p.mod) + waitKey, rev = revOf(partOf(p.mod.id), part), known = (x, r) => (r === null ? `json ${JSON.stringify(x === undefined ? null : x)}` : `rev ${r}`);
    const drawn = [known(part, rev)].concat(app.readsOf(p.mod.id).map((id) => { const x = app.last ? app.last.panels[id] : null; return known(x, revOf(id, x)); })).join('\n');
    if (p.drawn === drawn && p.names === names && !older && !stale) {
      if (p.state === 'ready' && !p.note && typeof p.mod.same === 'function') {
        try { p.mod.same(p.body, shownData(p.mod, part.data), p.ctx); } catch { /* the next part that differs draws the panel whole */ }
        helpLines(p, p.state);  // same() can draw the body again, and take a line in it out
        textParts(p.body);
      }
      return true;
    }
    // Drawn whole (ctx.whole): the first draw, asked for (redrawAll, ctx.redraw), or the model names changed, whatever
    // else changed too.
    p.whole = p.drawn === undefined || p.names !== names;
    p.drawn = drawn; p.names = names; p.rev = rev;
    return false;
  }
  // The rev the live feed gave part id (the server raises it at each change of that part), with the server's run it
  // counts in (revsRun): a server started again counts its revs from 1, so a rev of another run is another part, and a
  // feed that reconnects to the same run draws no panel again. A snapshot that names no run: the count of the feed's
  // snapshots in its place, so a rev of another snapshot is another part.
  // null for a part the feed gave no rev (data.js, a server with no revs) or not the part the page holds for id.
  function revOf(id, part) {
    const last = app.last;
    if (!last || !(last.revs instanceof Map) || !last.revs.has(id) || last.panels[id] !== part) return null;
    return `${last.run ?`run ${last.run}` : `seq ${app.feedSeq}`}:${last.revs.get(id)}`;
  }
  // The revs of a snapshot's panels (revs: {panel id: rev}): only a whole number from 1 is a rev.
  const revOk = (v) => Number.isInteger(v) && v >= 1;
  const revsOf = (revs) => new Map(revs && typeof revs === 'object' && !Array.isArray(revs) ? Object.entries(revs).filter(([, v]) => revOk(v)) : []);
  const partRevsOf = (m) => new Map(m && typeof m === 'object' && !Array.isArray(m)
    ? Object.entries(m).filter(([, v]) => v && typeof v === 'object' && !Array.isArray(v)).map(([k, v]) => [k, revsOf(v)]) : []);
  // What is wrong with a panel's part, {state, message, raw}: the state 'error' with what the panel says, or 'ready'.
  function partFault(part) {
    const from = remote() ? 'the build machine' : 'Conveyor', From = remote() ? 'The build machine' : 'Conveyor';
    if (!part || typeof part !== 'object') return { state: 'error', message: `${From} sent nothing for this panel, so the Board cannot show it. If this continues, press Restart the Board's feed, below.`, raw: '' };
    if (typeof part.error === 'string' && part.error) return { state: 'error', message: `The Board could not get this panel from ${from}, so it cannot show it. ${retryText()}`, raw: part.error };
    if (!part.data || typeof part.data !== 'object') return { state: 'error', message: `${From} sent no data for this panel, so the Board cannot show it. If this continues, press Restart the Board's feed, below.`, raw: '' };
    return { state: 'ready', message: null, raw: '' };
  }
  // A panel that shows data, or its empty state (Self-heals' sort line over empty lists), keeps it through a failed
  // read, with a short note above it: true when it did. Emptied, it moved all below it up, and its next good read built
  // it anew: each open "Every step", output and inner scroll was closed or reset.
  function keptThrough(p, state, raw) {
    if (p.note) { p.note.remove(); p.note = null; }
    if (state !== 'error' || (!['ready', 'empty'].includes(p.state) && !failedDraft(p))) return false;
    p.note = h('div', 'panel-note');
    p.note.setAttribute('role', 'status');
    p.note.append(unread(`The Board could not read ${p.mod.title} just now, so it shows what it read last. If this continues, press Restart the Board's feed, below.`, raw), restartHere(`${p.mod.id}:note`));
    p.body.prepend(p.note);
    if (p.mod.id !== 'health') faultsChanged();
    return true;
  }
  // Draws one panel from its own part. A part equal to the one drawn last leaves the panel untouched, but a panel
  // with same(body, data, ctx) is told that part came again (the Board weighs a snapshot by when it was begun,
  // so one equal to a snapshot it turned away is still news to it). A panel that throws shows its own error and takes
  // no other panel with it. It does not cut the panel to its length: each caller runs arrange() or arrangeSoon() after
  // it, which cuts every panel of the tab in one read round and one write round (a cut here laid the page out once a panel).
  // A collapsed or data-ct-off panel (folded) is not drawn, its first draw and a part that cannot be read too: see
  // defer. Expanding or showing it again draws it with its latest part (applyLayout, ct-shell.js), even a part equal to
  // the one it was drawn from last. While it opens, p.opening is true: a panel file that draws its other panels too
  // (later) draws this one.
  function draw(p, part, opening) {
    if (!opening && folded(p)) { defer(p, part); return; }
    p.opening = !!opening;
    try { drawNow(p, part); } finally { p.opening = false; }
  }
  const panelDraft = (p) => app.hasDraft(p.body.querySelectorAll('input, textarea'));
  const failedDraft = (p) => p.state === 'error' && panelDraft(p) && p.body.querySelector('[data-draw-error]');
  function drawNow(p, part) {
    const was = p.dirty;
    // Its fault is again its state and note (panelFaults): a stale panel is always drawn below (drawnFrom), and that
    // draw tells Health once its new state is set. Told here, Health read the state from before and drew twice.
    p.dirty = false; p.later = undefined; p.fault = false;
    if (drawnFrom(p, part, was)) return;
    p.renders += 1;
    p.el.dataset.renders = String(p.renders);
    const fault = partFault(part);
    // A new Time or Date (redrawAll) reaches the kept rows' time tooltips too.
    if (keptThrough(p, fault.state, fault.raw)) { retitle(p.body); return; }
    p.historyNote?.remove();
    const state = drawBody(p, part, fault);
    if (state === 'ready' || state === 'empty') app.drawSucceeded(p.mod.id);
    if (typeof p.mod.older === 'function' && app.histError && (state === 'ready' || state === 'empty')) {
      p.historyNote = unread('The Board could not read the history. Older entries may be missing or out of date.', app.histError);
      p.historyNote.setAttribute('role', 'status');
      // The panel can patch its entire body when the user changes views.
      p.historyNote.classList.add('help-line');
      p.body.before(p.historyNote);
    }
    helpLines(p, state);
    retitle(p.body);
    textParts(p.body);  // the long runs of text drawn as parts (parts/app-parts.js)
    p.state = state;
    setData(p.el, 'state', state);
    if (p.mod.id !== 'health') faultsChanged();
  }
  // The help lines of panel p (its mod's help: app.js, panel()), only in the state 'ready', each line at its place. A
  // line's place is the panel's head, or the first element of the body its selector finds: a part that is not drawn
  // has no line, and an empty, error or project-choice state has none. Lines at one place keep the order of the list. A
  // help line a panel draws itself (no data-help) is its own.
  // A line at its place with its text stays; only a missing line is added, and only an old line with no place is taken
  // out: taken out and put back at each draw, the body under it moved down and up at each refresh (#1972, #2012).
  function helpLines(p, state) {
    const help = state === 'ready' && p.mod.help ? p.mod.help : [];
    const old = new Set(p.el.querySelectorAll('.help-line[data-help]')), last = new Map();
    // A 'beforeend' line is in place when only help lines come after it in its place.
    const atEnd = (n) => { for (let x = n.nextElementSibling; x; x = x.nextElementSibling) if (!old.has(x)) return false; return true; };
    help.forEach(([sel, where, text]) => {
      const at = sel === '.panel-head' ? p.el.querySelector('.panel-head') : p.body.querySelector(`${sel}:not(.help-line)`);
      if (!at) return;
      const key = `${sel}|${where}`, prev = last.get(key);
      const here = where === 'afterend' ? (prev || at).nextElementSibling : (prev ? prev.nextElementSibling : Array.from(at.children).find((x) => old.has(x)));
      let line = here && old.has(here) && here.textContent === text && (where === 'afterend' || (here.parentNode === at && atEnd(here))) ? here : null;
      if (line) old.delete(line);
      else {
        line = h('p', 'board-from help-line', text);
        line.dataset.help = 'panel';
        (where === 'afterend' ? (prev || at) : at).insertAdjacentElement(where, line);
      }
      last.set(key, line);
    });
    old.forEach((x) => x.remove());
  }
  // The project choice of panel p, built once for each pickKey (see drawBody); the panel's state is then 'empty'.
  function drawPick(p, pick) {
    if (p.pick !== pick) {
      p.pick = '';
      p.body.replaceChildren(pickBlock(p.mod)); p.ctx.headActs(); p.ctx.title(null);
      p.count.textContent = ''; p.count.hidden = true;
      p.pick = pick;
    }
    return 'empty';
  }
  // Clears panel p's body and head actions when its state leaves or is not 'ready'. An empty panel that states
  // emptyInPlace (Needs you) and stays empty is drawn in place (ctx.patch) and true is given back: what it says under
  // its tick (its fix cards, opened with "N more") keeps its nodes and the focus in them. Another panel's empty() can
  // write on the body itself (Health's dataset), so it is drawn anew.
  function emptyInPlace(p, state, data) {
    const mod = p.mod, stays = state === 'empty' && p.state === 'empty' && mod.emptyInPlace === true;
    if (!stays && (state !== 'ready' || p.state !== 'ready')) p.body.replaceChildren();
    if (state !== 'ready' || p.state !== 'ready') p.ctx.headActs();
    if (!stays) return false;
    const fresh = h('div');
    mod.empty(fresh, p.ctx, data);
    p.ctx.patch(p.body, Array.from(fresh.childNodes));
    return true;
  }
  // Draws panel p's body for its part and what is wrong with it (partFault); gives back the state it is drawn in: the
  // state 'error' when the panel threw.
  function drawBody(p, part, { state, message, raw }) {
    const mod = p.mod;
    p.readTime?.remove();
    p.readTime = null;
    // A new part or Save/Cancel must get to draw. Keep the live controls that
    // emptyInPlace clears so a second throw can put them back with their handlers.
    const previousError = failedDraft(p);
    const draft = previousError && Array.from(p.body.childNodes).filter((node) => node !== previousError);
    try {
      // A panel that holds one project, with every project shown: the project choice, no project's data. Its state is
      // 'empty', so the next draw of a project builds it whole. The choice is built once for each pickKey: built again
      // for each new snapshot (its read time differs), it would take the keyboard focus off the button that has it.
      const shown = state === 'ready' ? shownOf(mod, part) : { pick: '', data: null, empty: false };
      p.part = part;  // ctx.unfiltered(): the part drawn, before the machine head's filter cuts it
      p.draws += 1;  // counts body draws (unlike keptThrough), so ct-shell detects redrawAll() of the same part object
      if (shown.pick) return drawPick(p, shown.pick);
      p.pick = '';
      // Waiting for the part the snapshot left out (GET part): the loading state; an ask that failed, its error.
      if (shown.wait && !shown.wait.failed) {
        p.body.replaceChildren(skeleton());
        if (partOf(mod.id) === 'tests') p.body.prepend(h('p', 'tests-fact', 'Reading the tests'));
        if (mod.id === 'selfheals') p.body.prepend(h('p', 'tests-fact', 'Reading the self-heals list'));
        p.ctx.headActs();
        putCount(p, null);
        return 'loading';
      }
      if (shown.wait) ({ state, message, raw } = { state: 'error', message: `The Board could not get this project's data, so it cannot show it. ${retryText()}`, raw: shown.wait.failed });
      const data = shown.data;
      if (shown.empty) state = 'empty';
      if (emptyInPlace(p, state, data)) { /* drawn in place */ }
      else if (state === 'error') {
        mod.error(p.body, message, p.ctx);
        const detail = raw && p.body.querySelector('.state-detail');
        if (detail) tip(detail, details(raw));
        // The restart the message names, next to it.
        (p.body.querySelector('.state-error') || p.body).append(restartHere(`${p.mod.id}:err`));
      }
      // An empty panel is given its data too: what it says under its tick may need it (Needs you's retried pushes).
      else if (state === 'empty') mod.empty(p.body, p.ctx, data);
      else mod.render(p.body, data, p.ctx);
      const viewed = partOf(mod.id) === 'tests' ? project(data) : data;
      const isStale = mod.id === 'selfheals' ? viewed?.healsStale : partOf(mod.id) === 'tests' ? viewed?.testsStale : false;
      const builtAt = mod.id === 'selfheals' ? viewed?.healsBuiltAt : partOf(mod.id) === 'tests' ? viewed?.testsBuiltAt : null;
      if (isStale && !viewed?.refreshError && Number.isFinite(builtAt) && builtAt > 0) {
        p.readTime = h('p', 'tests-fact help-line', `Data from ${stamp(builtAt)}. The Board reads the new data now.`);
        p.readTime.setAttribute('role', 'status');
        p.body.before(p.readTime);
      } else if (mod.id === 'selfheals' && data?.healsStale) {
        const reads = data.heals.map((row) => {
          const at = parse(row.readAt);
          return `${row.repo} · ${at === null ? 'read time unknown' : 'read ' + stamp(at)}`;
        });
        for (const row of data.healsMissing || []) {
          reads.push(`${row.repo} · ${row.error ? 'No list available' : 'Reading the self-heals list'}`);
        }
        p.readTime = h('p', 'tests-fact', reads.join(' · '));
        p.body.prepend(p.readTime);
      }
      if ((partOf(mod.id) === 'tests' || mod.id === 'selfheals') && data?.refreshError) {
        const list = mod.id === 'selfheals' ? 'the self-heals list' : 'the tests';
        p.note = unread(`The Board could not refresh ${list}. It shows the last read and will try again.`, data.refreshError);
        p.body.prepend(p.note);
      }
      putCount(p, state === 'ready' && mod.count ? mod.count(data) : null);
    } catch (e) {
      state = 'error';
      p.ctx.headActs();
      // The page's own fault: what to try, and the error itself on tap.
      const error = stateBlock('error', `The Board could not draw ${mod.title}`, 'Reload the page to draw it again.');
      error.dataset.drawError = mod.id;
      if (draft) p.body.replaceChildren(error, ...draft);
      else if (panelDraft(p)) p.body.prepend(error);
      else p.body.replaceChildren(error);
      tip(p.body.querySelector('.state-detail'), details(String((e && e.message) || e)));
      app.newView();
    }
    return state;
  }
  // Panel p's header count n (none: null). Written only when it differs: a part that moved only its read time (readAt)
  // draws the panel with the same count.
  function putCount(p, n) {
    setText(p.count, n === null || n === undefined ? '' : String(n));
    setHidden(p.count, p.count.textContent === '');
  }
  // What panel mod shows of a part that can be read (partFault 'ready'), for drawBody and defer alike: {pick} the
  // project choice (pickKey) and no data, or {data} as shown and whether it is empty.
  function shownOf(mod, part) {
    const pick = pickKey(mod);
    if (pick) return { pick, data: null, empty: false };
    const wait = waiting(mod);
    if (wait) return { pick: '', wait, data: null, empty: false };
    const data = shownData(mod, withOlder(mod, part.data));
    return { pick: '', data, empty: mod.isEmpty(data) };
  }
  // True when panel p is hidden by a shell view (data-ct-off: parts/ct-shell.js).
  function off(p) {
    return p.el.hasAttribute('data-ct-off');
  }
  // True when panel p is hidden by a shell view (data-ct-off) or collapsed by its collapse control (its body hidden):
  // its draw waits until it is shown and open. A panel with neither is always drawn.
  function folded(p) {
    return off(p) || (p.body.hidden && !!(p.tools && p.tools.collapse));
  }
  // For a panel file that draws all its panels from one part at a draw of its own (Board, Rules, Tests: ctx.later):
  // true when panel p is collapsed or hidden by data-ct-off and not opening, so that draw leaves it out. Not marked yet,
  // it is marked dirty with the part drawn last (defer), so expanding or showing it again draws it.
  function later(p) {
    if (p.opening || !folded(p)) return false;
    if (!p.dirty && app.last) defer(p, app.last.panels[partOf(p.mod.id)]);
    return true;
  }
  // A collapsed or data-ct-off panel given part: its body is not touched, its first draw and a part that cannot be read
  // too. It is marked dirty and keeps part until it opens or shows again (p.later). Its head count follows part, as
  // drawBody would count it. Its head's actions are taken out: drawn from an older part, they act on lines it no longer
  // names (Declined's "Dismiss all (n)" armed at n); reopening draws them again. So is a project its title named
  // (ctx.title): the project may have changed. Its fault is p.fault (panelFaults reads it in place of the state and the
  // note it was drawn with), so Health still says a deferred panel cannot be read. Its folded(data, ctx, body) gets its
  // render's data.
  function defer(p, part) {
    const fault = partFault(part).state === 'error', was = p.dirty ? p.fault : (p.state === 'error' || !!p.note);
    p.dirty = true; p.later = part; p.fault = fault;
    let n = null, shown;
    if (!fault) {
      try { shown = shownOf(p.mod, part); if (shown.pick || shown.wait) shown = null; } catch { shown = null; }
      try { if (shown && !shown.empty && p.mod.count) n = p.mod.count(shown.data); } catch { n = null; }
      try { if (shown && typeof p.mod.folded === 'function') p.mod.folded(shown.data, p.ctx, p.body); } catch { /* its expand draws it */ }
    }
    putCount(p, n);
    p.ctx.headActs(); p.ctx.title(null);
    if (was !== fault && p.mod.id !== 'health') faultsChanged();
  }

  // ---- Customize (Preferences): density, theme, time, date, open at start ----
  function choice(name, values, current, pick) {
    const set = h('fieldset', 'choice');
    set.append(h('legend', null, name));
    values.forEach((v) => {
      const label = h('label', 'choice-item'), input = h('input');
      input.type = 'radio'; input.name = `choice-${name.toLowerCase()}`; input.value = v; input.checked = v === current;
      input.addEventListener('change', () => pick(v));
      // A word is shown capitalized ("Compact"); a form ("mm/dd/yyyy", "12-hour") as it is.
      label.append(input, h('span', null, /^[a-z]+$/.test(v) ? v[0].toUpperCase() + v.slice(1) : v));
      set.append(label);
    });
    return set;
  }
  // Open at start: whether a Claude Code session's start opens the Board in the browser (board_open). It is kept on the
  // server, in open.json beside time.json (POST /open-at-start), so every browser shows the same choice; it is read
  // once, at the page's first draw of Customize as it loads. On until then, and when the server keeps none. The read
  // does not hold a reload to a new copy (uncounted): the new page reads it again, and an answer that is late or never
  // comes would keep the page on the old copy.
  let openAtStart = true, openRead = false, openPending = null, openSaved = false;
  function readOpenAtStart() {
    openRead = true;
    uncounted('open.json').then((r) => (r && r.ok ? r.json() : null)).then((o) => {
      if (!openSaved && o && typeof o.openAtStart === 'boolean' && o.openAtStart !== openAtStart) { openAtStart = o.openAtStart; drawCustomize(); }
    }).catch(() => {});
  }
  async function pickOpenAtStart(v) {
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    const anchor = doc.querySelector('[data-focus="prefs:open-at-start"]');
    if (af?.isRunning?.('prefs:open-at-start')) return;
    openPending = v === 'on';
    const ctrl = af ? af.start({
      key: 'prefs:open-at-start', focus: 'prefs:open-at-start', btn: anchor, inline: true,
      repo: '', page: 'Preferences', dest: '', sub: '', running: 'Saving', done: 'Saved',
      onShow: () => { const s = byId('customize'), o = byId('customize-open'); if (s?.hidden && o) o.click(); },
      onDraw: drawCustomize,
    }) : null;
    drawCustomize();
    try {
      const r = await post('open-at-start', { openAtStart: openPending });
      if (!r.ok) {
        const body = typeof r.text === 'function' ? await Promise.resolve(r.text()).then((t) => String(t || '').trim(), () => '') : '';
        throw new Error(body || `HTTP ${r.status}`);
      }
      openAtStart = openPending;
      openSaved = true;
      openPending = null;
      ctrl?.ok();
      drawCustomize();
    } catch (err) {
      const msg = `Open at start was not saved: ${err.message}`;
      openPending = null;
      ctrl?.fail({ reason: msg });
      say(msg);
      drawCustomize();
    }
  }
  function addAnchor(set, focus) {
    const anchor = h('span', 'af-anchor');
    anchor.dataset.focus = focus;
    set.append(anchor);
    return set;
  }
  // Preferences: the Density, Theme, Time, Date, Open at start and Notifications choices.
  function drawCustomize() {
    const box = byId('customize-body'), open = byId('customize-open');
    if (!box) return;
    if (!openRead) readOpenAtStart();
    const held = doc.activeElement && box.contains(doc.activeElement) ? doc.activeElement.id || doc.activeElement.value : null;
    const l = lay();
    const items = [
      choice('Density', DENSITIES, app.prefs.density, (v) => change(() => { app.prefs.density = v; })),
      choice('Theme', THEMES, app.prefs.theme, (v) => change(() => { app.prefs.theme = v; })),
      addAnchor(choice('Time', CLOCKS, app.prefs.time, (v) => change(() => { app.prefs.time = v; })), 'prefs:time'),
      choice('Date', DATES, app.prefs.date, (v) => change(() => { app.prefs.date = v; })),
    ];
    const start = addAnchor(choice('Open at start', ['on', 'off'], (openPending ?? openAtStart) ? 'on' : 'off', pickOpenAtStart), 'prefs:open-at-start');
    if (openPending !== null) start.querySelector('input:not(:checked)').disabled = true;
    items.push(start);
    if (window.CT_NOTIFY && typeof window.CT_NOTIFY.renderPrefs === 'function') items.push(window.CT_NOTIFY.renderPrefs(app));
    box.replaceChildren(...items);
    window.ACT_FEEDBACK?.sync?.(box);
    if (held) { const again = byId(held) || box.querySelector(`input[value="${held}"]`); DASH_FOCUS.focusQuiet(again); }
    const n = l.hidden.length;
    open.querySelector('.label').textContent = n ? `Customize (${n} hidden)` : 'Customize';
  }

  // ---- the head line's tiles ----
  // Each tile is a figure over its label, a link to the panel that holds its detail, on that panel's tab. They are
  // drawn on every tab from the last data, whichever tab the parts are for, and count like a panel's figures.
  const DASH = '—';
  const panelHref = (id) => `index.html?tab=${modules.has(id) ? tabOf(id) : 'overview'}#panel-${id}`;
  // Opens the tab a panel is on, expands the panel when it is collapsed (a jump goes to what the panel shows) and takes the focus
  // to it; a panel the owner hid says where to bring it back (hiddenSaid, also the Rules bar's line: parts/rules-studio.js).
  // set: params() of the new address alone (setTab's: Needs you's ?view=).
  const hiddenSaid = (title) => `${title} is not on the page. Use Customize to show it again.`;
  function goTo(id, set) {
    if (!modules.has(id)) return;
    setTab(tabOf(id), true, set);
    const p = panels.get(id);
    if (p.el.hidden) { say(hiddenSaid(p.mod.title)); return; }
    app.expand(id);
    p.el.tabIndex = -1;
    if (typeof p.el.scrollIntoView === 'function') p.el.scrollIntoView({ block: 'start', behavior: motion() ? 'smooth' : 'auto' });
    DASH_FOCUS.focusQuiet(p.el);
  }
  function buildHead() {
    const box = byId('stats');
    if (!box || !app.headMod) { if (box) box.hidden = true; return; }
    box.setAttribute('aria-label', app.headMod.label || 'At a glance');
    const tiles = app.headMod.tiles.map((spec) => {
      const a = h('a', 'stat'), fig = h('span', 'stat-fig'), value = h('span', 'stat-value'), sub = h('span', 'stat-sub');
      const mark = h('span', 'stat-mark'), said = h('span', 'sr-only'), gap = h('span', 'stat-gap');
      a.href = panelHref(spec.panel); a.dataset.stat = spec.key;
      if (spec.drop) a.dataset.drop = String(spec.drop);
      mark.append(icon('warn'));
      fig.append(value, sub, mark);
      gap.hidden = true;
      a.append(fig, h('span', 'stat-label', spec.label), gap, said);
      const t = { spec, a, value, sub, mark, said, gap, words: '' };
      // A figure that leaves something out, or a dash, says why in words under it at the first tap (a phone has no
      // hover); the next tap opens its panel.
      a.addEventListener('click', (e) => {
        if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;  // a new tab or window opens it as a link
        if (t.words && t.gap.hidden) { e.preventDefault(); t.gap.textContent = t.words; t.gap.hidden = false; fitHead(); return; }
        if (!modules.has(spec.panel)) return;  // a page with the head alone (the retired account page): the link opens the Board
        e.preventDefault();
        goTo(spec.panel);
      });
      return t;
    });
    box.replaceChildren(...tiles.map((t) => t.a));
    app.headView = { box, tiles, nums: new Map() };
    drawHead();
  }
  let drawingHead = false;
  // One tile t of the head line, from the panels' parts (part(id): a panel's data, or null).
  function drawTile(t, part) {
    let r;
    try { r = t.spec.read(part, { money }) || {}; } catch { r = {}; }
    // A count moves through whole numbers only: the motion's in-between values are never shown as fractions.
    const known = num(r.value), fmt = typeof r.fmt === 'function' ? r.fmt : (v) => String(Math.round(v));
    const text = known ? fmt(r.value) : DASH;
    // A figure whose words change with its value the same (a cost that becomes an estimate: `~`) is drawn again too.
    if (app.headView.nums.get(t.spec.key) !== (known ? r.value : null) || t.value.textContent === '' || t.shown !== text) {
      t.shown = text;
      // The fit below measures the figure the count starts from; one that lands wider is fitted again when it lands.
      // With no motion the count lands at once, before the other tiles are written: the fit at the end measures it.
      t.value.replaceChildren(counter(app.headView.nums, t.spec.key, known ? r.value : null, (v) => (num(v) ? fmt(v) : DASH), () => { if (!drawingHead) refit(); }));
    }
    // Each value is written only when it differs: every refresh draws every tile.
    setText(t.sub, known && r.sub ? ` ${r.sub}` : '');
    setHidden(t.sub, !t.sub.textContent);
    setData(t.a, 'tone', known ? r.tone || t.spec.tone || null : null);
    setData(t.a, 'known', known);
    tileWords(t, r, known, text);
  }
  // A tile's words, from what its read gave (r), and its title.
  function tileWords(t, r, known, text) {
    // A figure that leaves something out has a mark, its words on hover, on a tap on the mark and to a screen reader.
    setHidden(t.mark, !r.left);
    t.a.classList.toggle('stat-partial', Boolean(r.left));
    const words = [r.left, r.said].filter(Boolean).join('; ');
    setText(t.said, words ? `, ${words}` : '');
    tip(t.mark, r.left ? words : '');
    // The words a tap shows under the figure: what it leaves out, or why it is a dash (the tile's dash, else not read).
    t.words = known ? r.left || '' : r.dash || 'Not read yet';
    if (!t.words) setHidden(t.gap, true);
    else if (!t.gap.hidden) setText(t.gap, t.words);
    setAttr(t.a, 'title', `${t.spec.label}: ${text}${known && r.sub ? ` ${r.sub}` : ''}${known ? '' : ` (${r.dash ? r.dash.toLowerCase() : 'not read'})`}${words ? `. ${words}` : ''}`);
  }
  function drawHead() {
    if (!app.headView) return;
    const part = app.partData;
    drawingHead = true;
    app.headView.tiles.forEach((t) => drawTile(t, part));
    drawingHead = false;
    refit();
    drawMachine(part);
    drawOverlays(part);
  }
  // What a panel's file draws apart from its panels (overlay({part, draw(data, ctx)}): the Rules' setup of a new repository, on the Rules tab),
  // from that part, whichever tab is open; given null when the part is not read. One that throws takes nothing with it.
  const overlays = [];
  function overlay(mod) {
    if (!mod || typeof mod.part !== 'string' || typeof mod.draw !== 'function') throw new Error('an overlay needs part and draw');
    overlays.push(mod);
  }
  function drawOverlays(part) {
    overlays.forEach((mod) => {
      try {
        // picking(): the tab in view shows the project choice (Show at every project, with more than one), as a panel of
        // it says by its ctx.picking(): the overlay draws no project over that choice. A part that lacks the project in
        // view (lacks(): its GET part not answered yet) is given as not read, so no other project's setup shows.
        mod.draw(lacks(mod.part) ? null : part(mod.part), { h, chip, submitter, money, post, undoLine, refusal, project, state: stateBlock, param, params, issueLink, depRef, depPicked,
          since, when, setTab, updatedAt: () => app.updatedAt, title() {}, relength() {}, expand: (id) => app.expand(id), hiddenSaid,
          // The Rules parts keep the setup's ctx as their own until the next snapshot (panels/rules.js take()), so it
          // carries what they draw with: the preset editor's Copy the file (parts/rules-presets.js), and the long texts
          // as parts at the end of each draw (lock, panels/rules.js), a raw text as rows with Copy (Check the box's refusal, parts/rules-suite.js), and the text parts (text: measures, parts/rules-rows.js), and the seat menus' model names (modelName: parts/board-seats.js).
          copyActs: (...a) => app.copyActs(...a), textRows: (...a) => app.textRows(...a), textParts, setHidden, setText, setAttr, text: app.findingText,
          modelName: (id, repo) => app.modelName(id, repo), focusQuiet: DASH_FOCUS.focusQuiet, only: projectOnly,
          picking: () => idsOf(app.tab).some((id) => panels.has(id) && app.needsPick(panels.get(id).mod)) });
      } catch { /* the overlay is not drawn */ }
    });
  }
  // The machine head, under the tabs on every tab: head.js states it (machine: {part, draw(el, data, ctx)}) and it is
  // drawn from that part, whichever tab is open; with no such part to draw (not read, or an error) it is not shown. Its links take app.panelHref (index.html's own: ct-shell.js).
  function drawMachine(part) {
    const el = byId('machine-head'), mod = app.headMod && app.headMod.machine;
    if (!el || !mod || typeof mod.draw !== 'function') return;
    const d = part(mod.part);
    // Written only when it differs: each head draw runs this, the part read or not.
    setHidden(el, !d);
    if (!d) return;
    try {
      mod.draw(el, d, { h, chip, money, text: app.findingText, post, undoLine, pausedSaid, project: projectOnly, sorted: projectSort, setProject, setProjectSort,
        focusQuiet: DASH_FOCUS.focusQuiet, focusInto: DASH_FOCUS.focusInto, updatedAt: () => app.updatedAt, get answerer() { return answerer(); }, panelHref: (id) => app.panelHref(id), goTo: (id) => (modules.has(id) ? (goTo(id), true) : false) });
    } catch { setHidden(el, true); }
  }
  // Above phone width, when the bar is too narrow for every tile, tiles go by their drop, lowest first; one with none always shows, and
  // the tiles never wrap: the ones that always show are the least room the tiles take. Their box (#stats in the KPI row, a
  // flex row that never wraps, ct-base.css) takes that least room as its minimum width, so it never moves a tile to a line of its own.
  // What a fit measures: each tile's text and which of its parts are hidden, the Restart button beside them, the density
  // and the window's width (fitHead() itself hides whole tiles, so those are left out).
  const fitKey = () => [window.innerWidth, app.prefs.density, byId('restart') ? byId('restart').hidden : '', ...app.headView.tiles.map((t) => `${t.a.textContent}|${Array.from(t.a.querySelectorAll('*'), (e) => (e.hidden ? 1 : 0)).join('')}`)].join('\n');
  // A fit lays the head out and measures it: drawHead() and a figure that lands fit it again only when that changed.
  let headQueued = false;  // a drawTabs() and drawHead() wait for the next frame (headSoon())
  // A resize (resized) fits it again when the head's box changed its width too (its room at the last fit): the box can
  // narrow with no change of the window's width.
  function refit(resized) {
    if (app.headView && (app.headView.fitted !== fitKey() || (resized && app.headView.box.clientWidth !== app.headView.room))) fitHead();
  }
  function fitHead() {
    if (!app.headView) return;
    const { box, tiles } = app.headView;
    app.headView.fitted = null;
    tiles.forEach((t) => { t.a.hidden = false; });
    box.style.minWidth = '';
    if (!box.clientWidth) return;  // Leave the fit unset so the shell refits when it shows the strip.
    app.headView.fitted = fitKey();
    // The phone strip scrolls all its figures together, including the feed state.
    if (app.fixedLayout && window.innerWidth <= 700) {
      app.headView.room = box.clientWidth;
      return;
    }
    const width = new Map(tiles.map((t) => [t, t.a.getBoundingClientRect().width || 0]));
    const sum = (list) => list.reduce((s, t) => s + width.get(t), 0);
    box.style.minWidth = `${Math.ceil(sum(tiles.filter((t) => !t.spec.drop)))}px`;
    const room = box.clientWidth;
    app.headView.room = room;
    let total = sum(tiles);
    tiles.filter((t) => t.spec.drop).sort((a, b) => a.spec.drop - b.spec.drop).forEach((t) => {
      if (total > room) { total -= width.get(t); t.a.hidden = true; }
    });
    // A tip open on a tile now hidden closes: placed again from its hidden item, it went to the page's corner.
    if (app.tipAt && tiles.some((t) => t.a.hidden && t.a.contains(app.tipAt))) closeTip();
  }

  // ---- the data refresh ----
  // The mark's three faults: each has a short line under the head that says what is not seen and the one thing to try,
  // and the Restart button is beside the mark then (on a phone, in the Menu beside it). A build of the card summaries
  // (building) ends by itself, so it has no button.
  const FEED_FAULTS = ['Stale', 'No data', 'Feed stopped'];
  const RESTART = 'press Restart the Board\'s feed, beside the mark above (in Menu on a phone)';
  function faultSaid(word, age, repo, building) {
    if (building) return `Conveyor is building the card summaries again after an update. The data is ${ago(age)} old and updates by itself.`;
    // No data has loaded yet, so the page does not know of a build machine (remote()): it names none.
    if (word === 'No data') return `No data: the page could not load the Board's data, so there is nothing to show. ${RESTART.charAt(0).toUpperCase()}${RESTART.slice(1)}.`;
    if (word === 'Feed stopped') return `Feed stopped: ${remote() ? 'the build machine' : 'the Board\'s feed'} stopped sending new data to this page. ${RESTART.charAt(0).toUpperCase()}${RESTART.slice(1)}.`;
    if (word !== 'Stale') return '';
    if (app.failedLoads > 1) return `Stale: the last refreshes could not reach ${remote() ? 'the build machine' : 'the Board'}. This is the last data that loaded. If this continues, ${RESTART}.`;
    const source = repo ? `the data for ${repo}` : 'the newest data';
    return `Stale: ${source} is ${age === null ? 'of unknown age' : `${ago(age)} old`}, so what you see can be out of date. If it stays old, ${RESTART}.`;
  }
  // Positive whole seconds as ms, or fallback when absent or invalid.
  const secMs = (s, fallback) => (Number.isInteger(s) && s > 0 ? s * 1000 : fallback);
  // Wait up to ALIVE_MS for the first alive.js. It can confirm unchanged cards of any age. For file dates
  // alone it can extend the stale limit only by the idle cycle (idleCycleSec, from dashboard_service.sh).
  function waitingOnBeat(age, record) {
    const beatDue = firstBeat !== null && now() - firstBeat <= ALIVE_MS;
    if (!beatDue || age === null || app.failedLoads > 1) return false;
    if (record) return age >= STALE_MS;
    if (age <= STALE_MS) return false;
    const cap = app.last ? app.last.idleCycleMs : null;
    return cap === null || age <= STALE_MS + cap;
  }
  // The mark's word and tone for data of this age (ms, or null when there is none): [word, tone].
  function markOf(age, record) {
    let word = 'Loading', tone = 'quiet';
    const idleMs = secMs(app.alive && app.alive.idleSec, 0);  // the slow idle cycle is not Stale (alive.js idleSec)
    if (app.alive !== null && !app.aliveOld && now() - app.aliveSeenAt > ALIVE_MS) { word = 'Feed stopped'; tone = 'bad'; }
    else if (!app.loaded) { if (app.failedLoads) { word = 'No data'; tone = 'bad'; } }
    else if (waitingOnBeat(age, record)) { /* Loading */ }
    else if (record && (age === null || age >= STALE_MS)) { word = 'Stale'; tone = 'warn'; }
    else if (age === null || age > STALE_MS + idleMs || app.failedLoads > 1) { word = 'Stale'; tone = 'warn'; }
    // Live only while the feed is open (it sends a panel's newest change, and can skip the ones between); fresh data
    // read from data.js at each refresh is Polling.
    else if (app.feedOpen) { word = 'Live'; tone = 'ok'; }
    else { word = 'Polling'; tone = 'ok'; }
    return [word, tone];
  }
  let metaWidthKey = '', lastRead = null;
  function status() {
    const el = byId('status'), up = byId('updated'), at = byId('updated-at');  // at: the update's clock time, for the figures strip (index.html)
    const parts = app.last?.panels, snapshots = parts?.belt?.data?.snapshots;
    // keptThrough leaves the cards on screen after a failed host read. Keep their date too.
    if (!parts?.belt?.error) {
      lastRead = snapshots && window.BELT_RULES.oldestRead(snapshots, parts.health?.data?.stream, app.alive?.stream, now() - STALE_MS);
    }
    const updated = lastRead ? lastRead.at : parts?.belt?.error || snapshots ? null : app.updatedAt;
    const age = updated === null ? null : now() - updated;
    const [word, tone] = markOf(age, lastRead);
    if (el.dataset.word !== word) { el.dataset.word = word; el.replaceChildren(chip(word, tone)); }
    // The restart is in the head only while the mark says the feed has a fault; else it is in the Health panel.
    const rs = byId('restart'), fault = FEED_FAULTS.includes(word);
    // A read that fails now can hide that the build ended: the general notice then.
    const building = word === 'Stale' && lastRead?.building === true && !parts?.belt?.error && app.failedLoads <= 1;
    const restart = fault && !building;
    window.UNITS?.tickPush(doc, fault);
    // The button takes room in the head line: a head draw queued for this frame fits it then, after its tiles.
    if (rs.hidden === restart) { rs.hidden = !restart; if (!headQueued) refit(); }
    // It runs on every 1 s tick: each value is written only when it differs.
    setText(up, updated === null ? 'never' : `${ago(age)} ago`);
    if (at) {
      const tests = app.tab === 'tests' && project(app.last?.panels?.tests?.data);
      const read = tests?.testsStale ? parse(tests.testsReadAt) : null;
      const rows = read !== null && read < updated ? ` · Tests read ${ago(now() - read)} ago` : '';
      setText(at, updated === null ? '' : `${stamp(updated)} ${window.DASH_APP.timezone().abbr}${rows}`);
    }
    // The clock and age use a monospace font. Refit when a longer zone or age takes room from the tiles.
    const key = [word, up.textContent.length, byId('clock').textContent.length, at?.textContent.length].join(' ');
    if (key !== metaWidthKey) {
      metaWidthKey = key;
      if (!headQueued) refit(true);
    }
    const banner = byId('banner');
    const text = faultSaid(word, age, lastRead?.repo, building);
    setHidden(banner, !text);
    setData(banner, 'tone', tone);
    setText(banner, text);
  }
  // A page in a background tab draws nothing: the 1 s timer does nothing, and an update is only kept (last) until the
  // page is shown again (shownAgain()).
  function tick() {
    if (doc.hidden) return;
    if (app.tipAt && !app.tipAt.isConnected) closeTip();
    const t = now();
    const zone = window.DASH_APP.timezone();
    setText(byId('clock'), `${stamp(t, { seconds: true })} ${zone.abbr}`);
    const local = byId('acct-local');
    if (local) setText(local, `${stamp(t, { seconds: true })} ${zone.abbr}`);
    app.retryParts(t);
    doc.querySelectorAll('time[data-since]').forEach((el) => {
      if (el.dataset.showParentAfter) setHidden(el.parentElement, t <= Number(el.dataset.showParentAfter));
      const off = Number(el.dataset.offset) || 0;
      const text = el.dataset.answered ? window.DASH_APP.needActions.answeredWhen(sinceMs(el), t)
        : ago(t - sinceMs(el) + off * 1000) + (el.dataset.suffix || '');
      if (el.textContent !== text) el.textContent = text;
    });
    if (app.timedPause && typeof app.timedPause.tick === 'function') app.timedPause.tick(doc, t);
    // A panel with a clock of its own moves with it (an equal part draws nothing). Health with no reading, or a failed
    // one, too: its tick starts Performance's live reads again (a collapse stops them; its expand draws nothing new).
    // A collapsed or data-ct-off panel whose folded() was fed by defer() without fault ticks too, even while p.state stays loading/empty.
    panels.forEach((p, id) => {
      if ((p.state !== 'ready' && !(id === 'health' && ['empty', 'error'].includes(p.state)) && !(p.dirty && !p.fault && typeof p.mod.folded === 'function'))
        || tabOf(id) !== app.tab || (off(p) && typeof p.mod.folded !== 'function') || typeof p.mod.tick !== 'function') return;
      try { p.mod.tick(p.body, p.ctx); } catch { /* the next part that differs draws the panel whole */ }
    });
    status();
    app.newView();
  }
  // A refresh round changes each panel's data in place (the panels' own in-place updates): no panel is drawn anew, so
  // the page never moves and is never scrolled by the Board.
  // The inner scroll of each panel body scrolled down (plus window scroll and .needs-deck-canvas.scrollTop via
  // holdScroll()), held for one round's draws and put back as they end, before the next frame, so no scroll of the
  // reader's own comes in between: { panels: [{ p, y }, ...], scroll }. A body whose new content is
  // shorter than the height it was cut to has less to scroll until arrange() cuts it again, so the browser cuts the
  // scroll short (got): cut keeps it, and putCut() puts it back after arrange(), unless the reader scrolled it since.
  const shownPanels = () => Array.from(app.grid.children).filter((el) => !el.hidden && !el.hasAttribute('data-ct-off') && panels.has(el.dataset.panel)).map((el) => panels.get(el.dataset.panel));
  function ruleInView() {
    const head = doc.querySelector('.topbar').getBoundingClientRect().bottom;
    for (const row of doc.querySelectorAll('.rules-row')) {
      const { top, bottom } = row.getBoundingClientRect();
      if (bottom > head && top < window.innerHeight) return { row, top };
    }
    return null;
  }
  const holdScroll = () => {
    const x = window.scrollX || 0, y = window.scrollY || 0;
    const win = (y > 0 || x > 0) && typeof window.scrollTo === 'function' ? { x, y } : null;
    const deck = doc.querySelector('.needs-deck-canvas');
    const rule = win && app.tab === 'rules' && ruleInView();
    return { win, rule, deck: deck && deck.scrollTop > 0 ? { el: deck, y: deck.scrollTop } : null };
  };
  function putScroll(s) {
    if (s.deck && s.deck.el.isConnected && s.deck.el.scrollTop !== s.deck.y) s.deck.el.scrollTop = s.deck.y;
    if (s.rule && s.rule.row.isConnected) {
      const { top, bottom } = s.rule.row.getBoundingClientRect();
      if (bottom > top) s.win.y = window.scrollY + (top - s.rule.top);
    }
    if (s.win && ((window.scrollX || 0) !== s.win.x || (window.scrollY || 0) !== s.win.y)) {
      window.scrollTo(s.win.x, s.win.y);
    }
  }
  const holdInner = () => ({
    panels: app.grid ? shownPanels().filter((p) => p.body.scrollTop > 0).map((p) => ({ p, y: p.body.scrollTop })) : [],
    scroll: holdScroll(),
  });
  let cut = [];
  function putInner(inner) {
    inner.panels.forEach((e) => {
      if (!e.p.el.isConnected) return;
      if (e.p.body.scrollTop !== e.y) e.p.body.scrollTop = e.y;
      e.got = e.p.body.scrollTop;
      if (e.got !== e.y) cut = cut.filter((c) => c.p !== e.p).concat([e]);
    });
    putScroll(inner.scroll);
  }
  function putCut() {
    const was = cut;
    cut = [];
    was.forEach((e) => { if (e.p.el.isConnected && e.p.body.scrollTop === e.got) e.p.body.scrollTop = e.y; });
  }
  // After the arrange() that arrangeSoon() queued: a frame asked for later runs after it in the same frame. The events
  // of one version ask for one frame, not one each.
  let cutQueued = false;
  function putCutSoon() {
    if (!cut.length) return;
    if (typeof window.requestAnimationFrame !== 'function') { putCut(); return; }
    if (cutQueued) return;
    cutQueued = true;
    window.requestAnimationFrame(() => { cutQueued = false; putCut(); });
  }
  // cut: the live feed's snapshot, which holds only the shown project's parts (askParts asks for the rest); data.js holds all.
  function apply(data, cut) {
    if (!data || typeof data !== 'object' || !data.panels || typeof data.panels !== 'object') { failed(); return; }
    app.loaded = true; app.failedLoads = 0;
    const was = app.last;
    // run: the server's run the revs count in (revsRun, dashboard_server_feed.py Events); null when it names none.
    const run = typeof data.revsRun === 'string' && data.revsRun ? data.revsRun : null;
    const idleCycleMs = secMs(data.idleCycleSec, null);
    app.last = { updatedAt: data.updatedAt, idleCycleMs, panels: Object.assign({}, data.panels), revs: revsOf(data.revs), partRevs: partRevsOf(data.partRevs), run, cut: cut === true };
    keepAsked(was); askParts();
    // A panel event the scroll holds (app-hold.js) is older than this snapshot: drawn when the hold ends, it would undo it.
    dropHeld('panel:');
    app.updatedAt = parse(data.updatedAt);
    title();
    window.CT_NOTIFY?.onSnapshot?.(app.last.panels);
    window.ACT_FEEDBACK?.onSnapshot?.();
    if (doc.hidden) return;
    // While the page scrolls, drawn when the scroll ends (app-hold.js), from the newest data, in one arrange() with the rest.
    hold('apply', () => {
      if (app.grid) setAttr(app.grid, 'aria-busy', 'false');
      const inner = holdInner();
      // Only the tab in view is drawn, from the parts the page holds when the scroll ends (GET part may have added to
      // them), not this snapshot's; the other tab's panels are drawn when it is opened.
      panels.forEach((p, id) => { if (tabOf(id) === app.tab) draw(p, app.last.panels[partOf(id)]); });
      putInner(inner);
      drawHead();
      drawTabs();
      if (holdArrange()) putCutSoon(); else { arrange(); putCut(); }
      status();
    });
  }
  // The Board's browser-tab title has the Overview tab's count of cards stopped for you ("Overview · 2"), so a tab in
  // the background shows it too. The account page (no grid) keeps its own title.
  function title() {
    if (!app.grid) return;
    const k = attention('overview');
    const w = app.termsWaiting?.();
    const counts = [k > 0 && k, w > 0 && `${w} waiting`].filter(Boolean).join(' · ');
    const t = counts ? `(${counts}) Conveyor Board` : 'Conveyor Board';
    if (doc.title !== t) doc.title = t;  // the same title set again is still a change to the page
  }
  // One panel's new part from the live feed: the panels drawn from it are drawn again, and with them the panels that
  // show a model's name when the part renamed one (see below); a panel of the other tab is kept for when that tab opens. A page with the head alone (the retired account page) has no panels: it keeps the change of
  // any part its snapshot holds, so its head tiles follow the feed as the Board's do.
  function applyPanel(msg) {
    if (!app.loaded || !msg || typeof msg !== 'object') return;
    const t = parse(msg.updatedAt);
    if (t !== null) { app.updatedAt = t; app.last.updatedAt = msg.updatedAt; }
    const known = typeof msg.id === 'string'
      && (panels.has(msg.id) || (!app.grid && Object.prototype.hasOwnProperty.call(app.last.panels, msg.id)));
    const names = namesKey();
    if (known) {
      const wasPart = app.last.panels[msg.id], wasRev = app.last.revs.get(msg.id);
      const wasPartRevs = app.last.partRevs instanceof Map ? app.last.partRevs.get(msg.id) : null;
      app.last.panels[msg.id] = msg.part;
      // A part with no rev is compared by its text, as a part of data.js is.
      if (revOk(msg.rev)) app.last.revs.set(msg.id, msg.rev); else app.last.revs.delete(msg.id);
      if (app.last.partRevs instanceof Map) {
        if (msg.partRevs && typeof msg.partRevs === 'object' && !Array.isArray(msg.partRevs)) app.last.partRevs.set(msg.id, revsOf(msg.partRevs));
        else app.last.partRevs.delete(msg.id);
      }
      panelUpdated(msg.id, wasPart, wasRev, wasPartRevs);
      window.CT_NOTIFY?.onSnapshot?.(app.last.panels);
      window.ACT_FEEDBACK?.onSnapshot?.();
    }
    title();
    if (doc.hidden) return;
    if (known) {
      // A panel that holds one project shows the project choice or its data by the project list, which is the machine
      // part's: a part that came also looks again at each panel that shows the choice, or has to now, with the part that
      // panel has (draw leaves one whose part and choice did not change as it is). A second project that joins, or all
      // but one that leave, with the panel's own part sent before, changes the panel the same.
      // A part that renamed a model (namesKey: a Rules part) looks again at every panel of the tab: one that shows the
      // model (Belt) is drawn with the new name; draw leaves one with the same names and parts as it is.
      const watch = (id) => { const p = panels.get(id); return Boolean(p.pick || pickKey(p.mod)); }, renamed = namesKey() !== names;
      const ids = idsOf(app.tab).filter((id) => renamed || app.drawsFrom(id, msg.id) || watch(id));
      if (ids.length) {
        const inner = holdInner();
        ids.forEach((id) => draw(panels.get(id), app.last.panels[partOf(id)]));
        putInner(inner);
        arrangeSoon();
        putCutSoon();
      }
      headSoon();
    }
    status();
  }
  // The server sends one event a changed part of a version: the tabs and the head are drawn at most once a frame, after
  // all the events that came before that frame. An event after the draw queues one more draw, of the same version or not.
  function headSoon() {
    if (headQueued) return;
    headQueued = true;
    const run = () => { headQueued = false; drawHead(); drawTabs(); };
    if (typeof window.requestAnimationFrame === 'function') window.requestAnimationFrame(run); else run();
  }
  // The feed opened or closed: the panel that reports this state (Health) is
  // drawn again from the part it has; the others are left as they are. A part Health could not read (partFault) shows
  // its error and Restart, above the rows of its last good read when it had one (drawBody, keptThrough): drawn again,
  // the focused Restart was put in anew and lost the focus, so Health is left as it is then, kept rows and all.
  function feedChanged(open) {
    if (app.feedOpen === open) return;
    app.feedOpen = open;
    const hp = panels.get('health'), kept = !!hp && !!app.last && partFault(app.last.panels[partOf('health')]).state === 'error';
    // Drawn anew when it is next drawn: now, when its tab opens, or when the page is shown again (shownAgain()).
    if (hp && !kept) hp.drawn = undefined;
    if (doc.hidden) return;
    status();  // Live or Polling
    if (!app.loaded || !hp || kept) return;
    if (tabOf('health') !== app.tab) return;
    // While the page scrolls, drawn when the scroll ends (app-hold.js), with the part Health has then.
    // A Health panel hidden by data-ct-off (not collapsed) still draws so its System badge follows the feed state.
    hold('feed:health', () => { draw(hp, app.last.panels[partOf('health')], off(hp) && !hp.body.hidden); arrangeSoon(); });
  }
  // The page shown again: drawn once from what it kept while hidden. Only a panel whose part changed while hidden is
  // drawn again (draw() leaves one with the part it drew as it is); a refresh skipped while hidden runs now, once.
  function shownAgain() {
    if (doc.hidden) return;
    if (app.grid && app.loaded) setAttr(app.grid, 'aria-busy', 'false');
    // A round as a live one: the parts that changed while hidden are changed in place.
    if (app.last) {
      const inner = holdInner();
      idsOf(app.tab).forEach((id) => draw(panels.get(id), app.last.panels[partOf(id)]));
      putInner(inner);
    }
    drawHead();
    arrangeSoon();
    putCutSoon();
    drawTabs();
    if (missed) { missed = false; app.aliveOld = true; refresh(); }
    tick();
  }
  // True when the page asked for the feed; false when this browser or address has none.
  function follow() {
    if (typeof window.WebSocket !== 'function' || !/^https?:$/.test(window.location.protocol)) return false;
    const socket = window.DASH_APP.openFeed(feedAsk(), (type, data) => {
      if (app.feed !== socket) return;
      if (type === 'snapshot') {
        app.feedSeq += 1;
        feedChanged(true);
        apply(data, true);
      } else {
        hold(`panel:${data && data.id}`, () => { if (app.feed === socket) applyPanel(data); });
      }
    }, closed);
    app.feed = socket;
    socket.addEventListener('open', () => { if (app.feed === socket) feedChanged(true); });
    socket.addEventListener('error', () => { if (app.feed === socket) feedChanged(false); });
    function closed(retry) {
      if (app.feed !== socket) return;  // a project switch already opened another feed
      feedChanged(false);
      if (!app.loaded && !app.dataAsked) readData();
      window.setTimeout(() => { if (app.feed === socket) follow(); }, retry);
    }
    return true;
  }
  function failed() {
    app.failedLoads += 1;
    // Before any data, a page that cannot load says so in every panel; after, the last snapshot stays.
    if (!app.loaded) panels.forEach((p, id) => { if (tabOf(id) === app.tab) draw(p, { error: NOTHING, data: null }); });
    if (!app.loaded) arrange();
    if (/^https?:$/.test(window.location.protocol) && typeof window.fetch === 'function') window.fetch(`alive.js?${now()}`).then(goLogin, () => {});
    status();
  }
  // The same address on each read: the server's ETag makes the browser's revalidation a 304 while the file is unchanged.
  function script(name, onload, onerror) {
    const s = doc.createElement('script');
    s.src = name;
    s.addEventListener('load', () => { s.remove(); onload(); });
    s.addEventListener('error', () => { s.remove(); if (onerror) onerror(); });
    doc.head.append(s);
  }
  function readData() {
    app.dataAsked = true;
    window.DASH = undefined;
    // A data.js that arrives after the feed opened, or after a feed snapshot, is older than what the feed drew: it is
    // dropped, so it never overwrites panels the feed's later changes do not redraw.
    const seq = app.feedSeq;
    script('data.js', () => { if (!app.feedOpen && seq === app.feedSeq) apply(window.DASH); }, failed);
  }
  // waitFeed: the page's first refresh, with the feed just asked for: data.js is not read, as the feed's first
  // message has the whole of it; follow's error handler reads it if the feed does not open.
  // A hidden page reads nothing (the feed stays open): missed asks shownAgain() for one refresh when it is shown.
  // aliveOld: the heartbeat read before the page was hidden is old, not stopped: status() does not judge the feed by it
  // until the refresh run when shown has read alive.js again (or failed to).
  // firstBeat: when the page asked for its first alive.js, until that read ends (status() waits on it); then null.
  let missed = false, firstBeat = null, beatRead = false;
  function refresh(waitFeed = false) {
    if (doc.hidden) { missed = true; return; }
    if (!app.feedOpen && !waitFeed) readData();
    if (!beatRead && firstBeat === null) firstBeat = now();
    // The first read's end draws the mark at once, with the idle wait it read.
    const beatEnd = () => { if (beatRead) return; beatRead = true; firstBeat = null; status(); };
    script('alive.js', () => {
      app.aliveOld = false;
      const a = window.DASH_ALIVE;
      if (!a || typeof a !== 'object' || parse(a.at) === null) { beatEnd(); return; }
      if (app.alive === null || a.at !== app.alive.at) app.aliveSeenAt = now();
      app.alive = a;
      app.newView(a.view);
      beatEnd();
    }, () => { app.aliveOld = false; beatEnd(); });
  }
  // The Board's feed (the collector) restarted, from the head, Pulse, Menu or a panel's button (restartHere()).
  // Progress shows at the pressed control via ACT_FEEDBACK and the answer shows in the shared message.
  function restart(opts = {}) {
    const af = window.ACT_FEEDBACK, focus = opts.focus || 'head-restart';
    const who = remote() ? 'the build machine' : 'the Board', Who = remote() ? 'The build machine' : 'The Board';
    if (af?.isRunning('feed-restart')) return Promise.resolve('');
    const handle = af?.start({
      key: 'feed-restart',
      focus,
      btn: opts.btn || null,
      page: opts.page || 'Alerts',
      running: 'Restarting',
      done: 'Started',
      onShow: typeof opts.onShow === 'function' ? opts.onShow : null,
      onDraw: opts.onDraw || null,
      onRetry: () => restart({ ...opts, btn: null }),
    });
    return post('restart', {}).then((r) => r.text().then((t) => {
      if (r.ok) return [true, 'Restarting. The page catches up in about a minute.'];
      return [false, `Not restarted: ${String(t).trim() || `${who} answered ${r.status}`}`];
    }), () => [false, `${Who} did not answer. Make sure that it is on. Then press Restart again.`])
      .then(([ok, text]) => {
        if (ok) handle?.ok({ doneText: 'Started', detail: text, showToast: true });
        else handle?.fail({ reason: text });
        return text;
      });
  }
  function watchMotion() {
    const root = doc.documentElement;
    const mq = typeof window.matchMedia === 'function' ? window.matchMedia('(prefers-reduced-motion: reduce)') : null;
    const set = () => { root.dataset.motion = mq && mq.matches ? 'off' : 'on'; };
    set();
    if (mq && mq.addEventListener) mq.addEventListener('change', set);
  }
  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    window.DASH_APP.holdScroll = holdScroll;
    window.DASH_APP.putScroll = putScroll;
    return { title, goTo, drawCustomize, refit, tick, draw, putCount, later, drawHead, restart, panelHref, buildHead, fitHead,
      shownAgain, follow, refresh, watchMotion, overlay, helpLines, holdInner, putInner, putCutSoon };
  });
})();
