// SPDX-License-Identifier: Apache-2.0
// The Board panel's filters (priority, area, label, and the count pressed at its head: counted(), parts/board-push.js), its sort and its groups (with the groups of held cards with no
// GitHub issue and of issues built and waiting for a PROD deploy). Part of panels/board.js, which asks
// for it by name (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/board.js, set when board.js asks for the part (DASH_APP.part, at the end).
  let KINDS, S, num, issues, lanes, notPushed, PART, elOf, button, draw, relength, LONG;
  // What board.js shares, read at draw time: startOn comes from a part asked for after this one (parts/board-cards.js).
  let later;
  // ---- every column filtered by priority, area and label, and sorted, the choice kept in the address ----
  // A card's priority and labels are its own, else its open issue's (open.issues). A card whose issue is closed
  // (landed) has neither, and the Board cannot say what they were: it matches no filter, so a filter hides it. Time in a
  // column: when it came there (the snapshot's since: when it was held from the control record, else when a snapshot
  // first saw it in that column, never when it was opened); ascending is the longest there first. No sort: the
  // column's own order (pick order in Queue).
  const PRIS = ['P0', 'P1', 'P2', 'P3'];
  const WHEN = { held: 'since', queue: 'since' };
  const SORTS = [['', 'Column order'], ['priority', 'Priority'], ['number', 'Number'], ['time', 'Time in column']];
  const pre = () => (typeof S.d.areaPrefix === 'string' && S.d.areaPrefix ? S.d.areaPrefix : null);
  const openBy = () => new Map(issues(S.d.open && S.d.open.issues).map((x) => [x.issue, x]));
  function facts(x, by) {
    const i = by.get(x.issue) || {}, labels = issues(x.labels).length ? x.labels : issues(i.labels), p = pre();
    return { pri: x.priority || i.priority || null, labels,
      areas: p === null ? [] : labels.filter((l) => l.startsWith(p)) };
  }
  function choice() {
    const p = S.ctx.param;
    return { pri: p('bprio') || '', area: p('barea') || '', label: p('blabel') || '', sort: p('bsort') || '', dir: p('bdir') === 'desc' ? 'desc' : 'asc' };
  }
  // Whether a filter is on (the sort is none): a column it empties says so, with Clear, not that it is empty.
  const filtering = () => { const v = choice(); return !!(v.pri || v.area || v.label || S.filter.text.trim()); };
  // Whether shape() sorts the column col: a sort is chosen and the column has its key.
  const sorted = (col) => { const v = choice(); return !!v.sort && !(v.sort === 'time' && !WHEN[col]); };
  function shape(col, list) {
    if (!list) return list;
    const v = choice(), by = openBy(), text = S.filter.text.trim().toLowerCase().replace(/^#/, '');
    const out = list.filter((x) => { const f = facts(x, by); return (!v.pri || f.pri === v.pri) && (!v.area || f.areas.includes(v.area)) && (!v.label || f.labels.includes(v.label))
      && (!text || String(x.issue).startsWith(text) || String(x.title || '').toLowerCase().includes(text)) && later.counted(col, x); });
    if (!sorted(col)) return out;
    const key = (x) => {
      const f = facts(x, by);
      if (v.sort === 'priority') return f.pri && PRIS.includes(f.pri) ? PRIS.indexOf(f.pri) : PRIS.length;
      if (v.sort === 'number') return num(x.issue) ?? Infinity;
      const t = Date.parse(x[WHEN[col]] || (by.get(x.issue) || {})[WHEN[col]] || '');
      return Number.isNaN(t) ? Infinity : t;
    };
    const s = v.dir === 'desc' ? -1 : 1;
    return out.map((x, i) => [x, key(x), i]).sort((a, b) => (a[1] === b[1] ? a[2] - b[2] : a[1] < b[1] ? -s : s)).map((x) => x[0]);
  }
  // The one row of filters and the sort of every column (the project is picked in the machine head, above the tabs).
  // The text box is the same node from one draw to the next, so what is typed keeps its place and the caret; the text
  // is kept through a reload of the page (ctx.keep), and read back when the box is first made.
  function textBox() {
    if (S.text) return S.text;
    const t = S.ctx.h('input', 'field board-select board-text');
    t.type = 'search'; t.placeholder = 'Search # or title…'; t.dataset.filter = 'text'; t.setAttribute('aria-label', 'Search every column by number or title');
    const was = S.ctx.kept('filter', 'board');
    if (typeof was === 'string') { S.filter.text = was; t.value = was; }
    t.addEventListener('input', () => { S.filter.text = t.value; S.ctx.keep('filter', 'board', t.value); draw(PART); });
    S.text = t;
    return t;
  }
  function clearFilters() {
    S.filter.text = '';
    S.ctx.keep('filter', 'board', '');
    if (S.text) S.text.value = '';
    S.ctx.params({ bprio: '', barea: '', blabel: '' });
    draw();
  }
  function makeSelect(act, name, opts, cur, cls) {
    const h = S.ctx.h, s = h('select', cls || 'field board-select');
    s.dataset.act = act; s.setAttribute('aria-label', name);
    const all = cur && !opts.some(([o]) => o === cur) ? opts.concat([[cur, cur]]) : opts;
    all.forEach(([value, text]) => { const o = h('option', null, text); o.value = value; o.selected = value === cur; s.append(o); });
    s.addEventListener('change', () => { S.ctx.params({ [act]: s.value }); draw(); });
    return s;
  }
  // Row 1 (.board-viewbar): unified search box, Sort dropdown + direction toggle, and + New issue on Local Markdown projects.
  function viewParts() {
    const h = S.ctx.h, v = choice();
    const sortGroup = h('div', 'board-sort-group');
    sortGroup.dataset.filter = 'sort-group';
    const dirLabel = v.dir === 'desc' ? 'Sort direction: descending (click for ascending)' : 'Sort direction: ascending (click for descending)';
    const dirBtn = h('button', 'btn btn-quiet board-sort-dir', v.dir === 'desc' ? '↓' : '↑');
    dirBtn.type = 'button'; dirBtn.dataset.act = 'bdir';
    dirBtn.setAttribute('aria-label', dirLabel); dirBtn.title = dirLabel;
    dirBtn.addEventListener('click', () => { S.ctx.params({ bdir: choice().dir === 'desc' ? 'asc' : 'desc' }); draw(); });
    sortGroup.append(h('span', 'board-sort-label', 'Sort:'), makeSelect('bsort', 'Sort every column by', SORTS, v.sort, 'field board-select board-sort-select'), dirBtn);
    const out = [textBox(), sortGroup];
    if (S.d && S.d.repo && window.DASH_LOCAL_ISSUES && window.DASH_LOCAL_ISSUES.isLocal(S.d.repo)) {
      const btn = h('button', 'btn btn-primary local-issue-new', '+ New issue');
      btn.type = 'button'; btn.dataset.act = 'local-issue-new';
      btn.addEventListener('click', () => window.DASH_LOCAL_ISSUES.openComposer(S.d.repo, btn));
      out.push(btn);
    }
    return out;
  }
  // Compact smart filter chip wrapping a native select so keyboard, mobile pickers, and change events stay native.
  function chipSelect(act, name, opts, cur, display) {
    const h = S.ctx.h, wrap = h('div', `board-smart-chip${cur ? ' is-active' : ''}`);
    wrap.dataset.filter = `chip-${act}`;
    wrap.append(h('span', 'board-chip-text', display), h('span', 'board-chip-caret', '▾'), makeSelect(act, name, opts, cur, 'board-chip-select'));
    return wrap;
  }
  // Persistent "? Why held" trigger + popover node so CT_OVERLAYS.popover() keeps a stable element across live refreshes.
  function whyHeldControl() {
    if (S.whyWrap) return S.whyWrap;
    const h = S.ctx.h, wrap = h('div', 'board-why-wrap');
    wrap.dataset.act = 'why-wrap';
    const btn = h('button', 'btn btn-quiet board-why-btn', '? Why held');
    btn.type = 'button'; btn.dataset.act = 'why-held';
    btn.setAttribute('aria-haspopup', 'dialog'); btn.setAttribute('aria-expanded', 'false'); btn.setAttribute('aria-controls', 'board-why-pop');
    const pop = h('div', 'board-why-pop');
    pop.id = 'board-why-pop'; pop.setAttribute('role', 'dialog'); pop.setAttribute('aria-label', 'Why an issue is held'); pop.hidden = true;
    btn.addEventListener('click', () => {
      if (window.CT_OVERLAYS && typeof window.CT_OVERLAYS.popover === 'function') {
        window.CT_OVERLAYS.popover(btn, pop, () => pop.replaceChildren(later.meanings()));
      } else {
        const open = pop.hidden;
        if (open) pop.replaceChildren(later.meanings());
        pop.hidden = !open; btn.setAttribute('aria-expanded', String(open));
      }
    });
    wrap.append(btn, pop);
    S.whyWrap = wrap;
    return wrap;
  }
  // Row 2 (.board-chipbar): smart filter chips (Priority, Area, Label, Status) and right-aligned ? Why held guide trigger.
  function chipParts() {
    const v = choice(), by = openBy(), p = pre();
    const labels = Array.from(new Set(Array.from(by.values()).flatMap((x) => issues(x.labels)))).sort();
    const areas = p === null ? [] : labels.filter((l) => l.startsWith(p));
    const areaName = (a) => (p !== null && a.startsWith(p) ? a.slice(p.length).replace(/^[:/]/, '') : a);
    return [
      chipSelect('bprio', 'Priority', [['', 'All']].concat(PRIS.map((x) => [x, x])), v.pri, v.pri ? `Priority: ${v.pri}` : 'Priority: All'),
      chipSelect('barea', 'Area', [['', 'All']].concat(areas.map((a) => [a, areaName(a)])), v.area, v.area ? `Area: ${areaName(v.area)}` : 'Area'),
      chipSelect('blabel', 'Label', [['', 'All']].concat(labels.map((l) => [l, l])), v.label, v.label ? `Label: ${v.label}` : 'Label'),
      later.statusChip(),
      whyHeldControl(),
    ];
  }
  const EMPTY = { held: 'Drag a card here to hold it.' };
  const UNMATCHED = { held: 'No held card matches the filter', queue: 'Nothing queued matches the filter' };
  // An empty queue says whether that is because issues are held, and where they are: "Nothing queued. Holds keep 12
  // issues back: see Held." (a link to the Held column); with none held, that nothing is open to build. held: Held's cards, or
  // null when the open issues were not listed.
  // heldBack: how many of Held's cards a hold keeps back; a card landed and not pushed, or landed and open for unmet
  // items (landedOpen), waits for no hold. null when the open issues were not listed.
  const isLandedOpen = (x) => window.DASH_REASONS.landedOpenCount(x) !== null;
  const heldBack = (held) => (Array.isArray(held) ? held.filter((x) => !notPushed(x) && !isLandedOpen(x)).length : null);
  function queueEmpty(held) {
    const h = S.ctx.h, li = h('li', 'board-empty board-queue-empty'), n = heldBack(held);
    if (n === null) { li.textContent = 'Nothing queued.'; return li; }
    if (!n) { li.textContent = 'Nothing queued, and nothing holds an issue: each open issue is on the belt, or Conveyor built it.'; return li; }
    const a = h('a', null, 'see Held');
    a.href = '#board-col-held';
    a.dataset.act = 'held-see';
    a.addEventListener('click', (e) => {
      e.preventDefault();
      const col = elOf(PART).querySelector('.board-col[data-col="held"]');
      if (col) { col.scrollIntoView({ block: 'nearest' }); const head = col.querySelector('.board-head'); if (head) { head.tabIndex = -1; S.ctx.focusQuiet(head); } }
    });
    li.append(`Nothing queued. Holds keep ${n === 1 ? '1 issue' : `${n} issues`} back: `, a, '.');
    return li;
  }
  // Every list of cards before the filter: Held and Queue, and the cards being built, in review, that need the owner
  // or landed today, which no column draws but a parent's parts and a split's slices read (parts/board-push.js).
  // Memoized by (S.d, lanes()) so every cards() helper reuses one unshaped view per draw pass.
  let rawCache = null;
  function unshaped() {
    const l = lanes();
    if (rawCache && rawCache.d === S.d && rawCache.l === l) return rawCache.out;
    const queue = l.queue === null ? null : l.queue.map((x, i) => Object.assign({}, x, { next: i + 1 })).concat(l.waits);
    const out = Object.assign({ held: l.held, queue }, ownCols(S.d));
    rawCache = { d: S.d, l, out };
    return out;
  }
  // The cards of Board part d that no column draws: building, in review, that need the owner and landed today (the
  // part of the project steered, or another project's, for its card's own lines: parts/board-cards.js).
  const ownCols = (d) => ({ building: issues(d.building), review: issues(d.review),
    needs: issues(d.waiting).map((x) => Object.assign({ waiting: true }, x)).concat(issues(d.blocked)), landed: issues(d.landed) });
  // Group by hold origin, then the first remaining reason. Each label has a group of its own.
  // Conveyor's own standing rules that name a rule are skipped by a rule too: one group.
  // A split comes first even when the owner also held the issue.
  // An issue whose landed card is all that holds it, open for unmet Done-when items (the snapshot's landedOpen), waits
  // for no one: a group of its own, apart from those that wait for the owner.
  const KNOWN_GROUPS = new Set(['card', 'parent', 'waits', 'approve']);
  const holdTitles = { parents: 'Parents of parts', new: 'New, not released', you: 'Held by you', changed: 'Held again after an edit', held: 'Held' };
  function holdGroup(x) {
    const c = later.ctl();
    if (later.slicesOf(x).length || later.splitHold(x) || issues(c?.planHeld).includes(x.issue)) return 'parents';
    const r = issues(x.reasons).find((why) => why?.kind === 'you');
    if (!r) return null;
    if (issues(c?.handHeld).includes(x.issue)) return 'you';
    if (typeof r.changed === 'string' && r.changed) return 'changed';
    return r.new === true || r.outside === true ? 'new' : 'held';
  }
  function groupOf(x) {
    const hold = holdGroup(x);
    if (hold) return hold;
    if (isLandedOpen(x)) return 'landedOpen';
    const R = window.DASH_REASONS, r = issues(x.reasons)[0];
    if (!r || typeof r !== 'object') return 'other';
    if (r.kind === 'label') return `label:${r.label}`;
    if (R.isNamedRule(r)) return 'rule';
    return KNOWN_GROUPS.has(r.kind) ? r.kind : 'other';
  }
  function groupTitle(key) {
    if (key.startsWith('label:')) return `Held by a label: ${key.slice(6)}`;
    const R = window.DASH_REASONS;
    return holdTitles[key] || { rule: 'Skipped by a rule', card: 'Already has a card', parent: 'Follow-ups whose parent did not land yet', waits: 'Waiting on another card', approve: 'Waits for your yes', other: R.UNKNOWN_REASON, landedOpen: R.LANDED_OPEN_GROUP }[key] || key;
  }
  // The help line under a held group's heading, for a group whose heading alone does not say enough; null for the others.
  const groupHelp = (key) => ({ card: 'Each of these issues has a card that landed, is blocked or was stopped. The chip on the issue says which.' }[key] || null);
  const groupRank = (key) => KINDS.indexOf(key.startsWith('label:') ? 'label' : key);
  // A column the filter emptied: what it would hold matches nothing, with Clear, so it is not taken for an empty column.
  function unmatched(tag, words) {
    const h = S.ctx.h, p = h(tag, 'board-empty board-unmatched', `${words} · `);
    p.append(button('Clear', 'btn-quiet', 'filter-clear', 'Clear the filter', clearFilters));
    return p;
  }
  // The held cards with no GitHub issue (the snapshot's queue.cards that say held; none when their record was not
  // read): all, and shown, those the column's filter keeps, as it keeps an issue (the card id in place of a number;
  // a card has no area or label, so a filter by one hides it).
  function heldCardsOf() {
    const all = (Array.isArray(S.d.cards) ? S.d.cards : []).filter((x) => x && x.held);
    return { all, shown: shape('held', all.map((x) => Object.assign({}, x, { issue: x.card }))) };
  }
  // A group of Held or Queue (a board-group): its title and count over its rows, open as the owner left it (S.groups,
  // by key), else as open says.
  function group(key, cls, title, count, rows, open) {
    const h = S.ctx.h, det = h('details', cls), sum = h('summary', 'board-group-head'), ul = h('ul', 'board-cards');
    det.dataset.group = key;
    sum.append(h('span', null, title), h('span', 'panel-count', count));
    ul.setAttribute('aria-label', title);
    ul.append(...rows);
    later.selAll(sum, rows);  // Select all (parts/board-select.js): rows with a box only
    det.append(sum, ul);
    det.open = S.groups.has(key) ? S.groups.get(key) : open;
    det.addEventListener('toggle', () => { S.groups.set(key, det.open); relength(); });
    return det;
  }
  // The held cards with no GitHub issue that the filter keeps (cards: heldCardsOf()), one more group of Held: they have
  // no issue to drag or queue, so each shows its kind and title, and Start now by its card id (startOn). Null when the
  // filter keeps none.
  function heldCards(cards) {
    const h = S.ctx.h, T = window.DASH_APP.text, xs = cards.shown, of = cards.all.length;
    if (!xs.length) return null;
    return group('cards', 'board-group', 'Held cards with no GitHub issue', xs.length === of ? String(of) : `${xs.length} of ${of}`, xs.map((x) => {
      const li = h('li', 'bcard'), title = x.title || 'untitled', sel = later.selKey(x), head = h('div', 'row-main bcard-top bcard-top-wrap');
      li.dataset.card = String(x.card);
      head.append(...later.selBox(li, sel, String(x.card)), S.ctx.issueLink({ name: x.kind }), T.fill(h('p', 'board-title'), title, S.d.repoUrl, new Set(T.pathsIn(title)), 'declined'));
      li.append(head, S.ctx.chip('Waiting for release', 'warn'), ...[later.startOn(x)].filter(Boolean));
      return li;
    }), xs.length <= LONG);
  }
  // The issues built and waiting for the owner's PROD deploy (the part's awaitingDeploy, labelled awaiting-deploy):
  // never picked, so not in the queue; under it, in a group of their own that is closed until opened, each with how long
  // it has waited. Null when there is none, or GitHub did not list them.
  function built() {
    const h = S.ctx.h, xs = issues(S.d.awaitingDeploy);
    if (!xs.length) return null;
    return group('built', 'board-group board-built', 'Built, waiting for your PROD deploy', String(xs.length), xs.map((x) => {
      const li = h('li', 'bcard');
      li.dataset.built = String(x.issue);
      li.append(S.ctx.issueLink(x), h('p', 'board-title', x.title || 'untitled'), ...(x.since ? [S.ctx.since(x.since, ' waiting')] : []));
      return li;
    }), false);
  }
  // ---- issuesNow live overlay (watch.py issuesNow lines, passed through dashboard_stream.py and boardOf) ----
  const issuesNowOf = (d) => {
    const line = d && d.issuesNow;
    if (!line || typeof line !== 'object' || typeof line.at !== 'string' || !Array.isArray(line.issues)) return null;
    const atMs = Date.parse(line.at);
    return Number.isFinite(atMs) ? { at: line.at, atMs, issues: line.issues } : null;
  };
  // Reconcile S.issuesNow with incoming board part d (read at `read` ms or null).
  function syncIssuesNow(cur, d, read) {
    if (d && d.streamLive === false) return null;
    const fresh = issuesNowOf(d);
    if (fresh) {
      if (read !== null && read > fresh.atMs) return cur && read <= cur.atMs ? cur : null;
      return !cur || fresh.atMs >= cur.atMs ? fresh : cur;
    }
    return cur && (read === null || read <= cur.atMs) ? cur : null;
  }
  const prioRank = (p) => (/^P[0-3]$/.test(p) ? PRIS.indexOf(p) : PRIS.length);
  // Apply an active issuesNow line to the snapshot's `by` map and `mine` set.
  function applyIssuesNow(d, by, mine, c, ctlAt, nowLine) {
    if (!nowLine || (d && d.streamLive === false)) return;
    const ctlWins = Boolean(c && ctlAt !== null && ctlAt > nowLine.atMs);
    // A newer raw control answer lacks unsaved start-rule holds (adopted()/heldnew()/filedheld()); keep a held
    // issuesNow row held unless startSeen records the owner's release/say on it.
    const seen = ctlWins ? new Set(issues(c.startSeen)) : null;
    nowLine.issues.forEach((n) => {
      if (!n || typeof n !== 'object' || num(n.issue) === null || n.issue <= 0) return;
      const prev = by.get(n.issue);
      if (prev) {
        const next = Object.assign({}, prev);
        if (typeof n.title === 'string') next.title = n.title;
        if (typeof n.priority === 'string') next.priority = n.priority;
        if (typeof n.now === 'boolean') next.now = n.now;
        by.set(n.issue, next);
      } else {
        by.set(n.issue, {
          repo: d.repo, card: null, issue: n.issue,
          title: typeof n.title === 'string' ? n.title : '',
          priority: typeof n.priority === 'string' ? n.priority : 'P3',
          labels: issues(n.areas),
          url: d.repoUrl ? `${d.repoUrl}/issues/${n.issue}` : null,
          now: n.now === true,
          justAdded: true,
          reasons: n.held === true ? [{ kind: 'you', new: true }] : [],
        });
      }
      if (typeof n.held === 'boolean') {
        if (!ctlWins) {
          if (n.held) mine.add(n.issue);
          else mine.delete(n.issue);
        } else if (n.held && !seen.has(n.issue)) {
          mine.add(n.issue);
        }
      }
    });
  }
  // Insert a queued row not in snapshot's d.queue into `queue`: pinned rows lead, then follow-ups before non-follow-ups
  // (upnext.jq), and justAdded rows stand at the end of their priority within that group; others use `ahead`.
  function insertQueued(queue, x, order, ahead) {
    const xFu = x.followup ? 0 : 1;
    const at = queue.findIndex((y) => {
      if (order.includes(y.issue)) return false;
      const yFu = y.followup ? 0 : 1;
      if (xFu !== yFu) return xFu < yFu;
      if (x.justAdded) return y.justAdded ? ahead(x, y) : prioRank(x.priority) < prioRank(y.priority);
      if (y.justAdded && prioRank(x.priority) === prioRank(y.priority)) return true;
      return ahead(x, y);
    });
    queue.splice(at < 0 ? queue.length : at, 0, x);
  }
  window.DASH_APP.part('board-filters', function (shared) {
    ({ KINDS, S, num, issues, lanes, notPushed, PART, elOf, button, draw, relength, LONG } = shared);
    later = shared;
    return { filtering, sorted, shape, clearFilters, viewParts, chipParts, EMPTY, UNMATCHED, heldBack, queueEmpty, unshaped, ownCols, groupOf,
      holdGroup, holdTitles, groupTitle, groupHelp, groupRank, unmatched, heldCardsOf, heldCards, built, syncIssuesNow, applyIssuesNow, insertQueued };
  });
})();
