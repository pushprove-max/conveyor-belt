// SPDX-License-Identifier: Apache-2.0
// Queue Studio's Issue Inspector (parts/board-inspector.js): renders the selected held or queued issue in an inline
// pane on wide layouts, or in Conveyor's native slide-over drawer (CT_OVERLAYS.dialog) on narrow containers. Reuses
// parts/board-cards.js (splitChip, sliceList, heldWhy, depList, depForm, startOn, changeView, rulesLink,
// waitingChip, chipsOf, movesOf, metaChip, queueStatusTags, statusNotices) and parts/board-seats.js (seats, seatSummary, projectOf).
(() => {
  'use strict';
  const NARROW_PX = 960;
  let S, num, issues, PART, elOf, hold, release, shift, button, draw, revealCard,
    unshaped, rows, projectOf, seats, seatSummary, chipsOf, splitChip, splitHold, sliceList, heldWhy,
    depList, depForm, startOn, changeView, rulesLink, waitingChip, movesOf, metaChip,
    heldChip, queueStatusTags, statusNotices, slicesOf;
  let drawerEl = null, cleared = false, lastRepo = null;

  // Content-box inline width of target, subtracting horizontal padding/border on .main-col to match @container panel-col.
  function inlineWidth(target, isContainer) {
    const rect = target && typeof target.getBoundingClientRect === 'function' ? target.getBoundingClientRect() : null;
    const w = rect ? rect.width : 0;
    if (!(w > 0 && isContainer && typeof window.getComputedStyle === 'function')) return w;
    const cs = window.getComputedStyle(target);
    const numPx = (v) => parseFloat(v) || 0;
    return w - numPx(cs.paddingLeft) - numPx(cs.paddingRight) - numPx(cs.borderLeftWidth) - numPx(cs.borderRightWidth);
  }

  // Whether the studio has too little width for the inline inspector pane (matching @container panel-col <= 960px,
  // viewport media query, or narrow dock layout).
  function isNarrow(el) {
    const col = el && el.closest ? el.closest('.main-col') : null;
    const target = col || (el && el.querySelector && el.querySelector('.board-studio'));
    const w = inlineWidth(target, Boolean(col));
    if (w > 0) return w <= NARROW_PX;
    if (typeof window.matchMedia === 'function') {
      if (window.matchMedia(`(max-width: ${NARROW_PX}px)`).matches) return true;
      const dock = document.getElementById('action-dock');
      if (dock && !dock.hidden && window.matchMedia('(max-width: 1279px)').matches) return true;
    }
    return false;
  }

  // Locate an issue entry { col, item } across Queue and Held from unshaped().
  function findEntry(issue) {
    if (issue === null || issue === undefined) return null;
    const raw = unshaped(), n = Number(issue);
    const match = (x) => x && (x.issue === n || String(x.issue) === String(issue));
    const q = issues(raw.queue).find(match);
    if (q) return { col: 'queue', item: q };
    const h = issues(raw.held).find(match);
    if (h) return { col: 'held', item: h };
    return null;
  }

  // Selected issue entry, or null if none is listed.
  function selectedEntry() {
    return findEntry(S.selected);
  }

  // Clear selection (and close any open drawer / dep composer for that issue) without picking another issue.
  function clearSelected() {
    const gone = S.selected;
    S.selected = null;
    S.expanded = null;
    cleared = true;
    if (gone !== null && S.dep === gone) { S.dep = null; S.depText = ''; }
    closeDrawer();
  }

  // Ensure S.selected points to a live issue on initial wide load; never auto-pick a different issue once selected
  // issue disappears (close the drawer instead), and never auto-pick on narrow layouts.
  function ensureSelected(el) {
    const repo = S.d ? S.d.repo : null;
    if (repo !== lastRepo) { lastRepo = repo; cleared = false; }
    if (S.selected !== null) {
      if (findEntry(S.selected)) return;
      clearSelected();
      return;
    }
    if (cleared || (drawerEl && window.CT_OVERLAYS && window.CT_OVERLAYS.shows(drawerEl))) return;
    if (el && isNarrow(el)) return;
    const raw = unshaped();
    const first = issues(raw.queue)[0] || issues(raw.held)[0] || null;
    S.selected = first && num(first.issue) !== null ? first.issue : null;
  }

  function isSplitReason(kind, r, label, item) {
    return kind === 'split' || (kind === 'you' && r.split) || (kind === 'card' && label === splitHold(item));
  }

  function releaseWarning(reasons, text) {
    const isSt = (r) => window.DASH_REASONS.isStanding(r, S.ctx.text.ruleName);
    const other = text.filter((_, i) => reasons[i]?.kind !== 'you' && !isSt(reasons[i]));
    return other.length ? `Release hold. It stays held: ${other.join(', ')}` : '';
  }

  function youGuidance(r, label, warning) {
    if (!warning && (r.changed || r.outside)) return `${label}.`;
    return `${label}. ${warning || 'Release hold to move it to Up Next.'}`;
  }

  // Plain-English hold guidance line(s) for each reason of a held issue.
  function holdGuidance(item) {
    const h = S.ctx.h, rs = issues(item.reasons);
    const box = h('div', 'why-block board-insp-why');
    const isSplit = Boolean(splitHold(item) || slicesOf(item).length);
    box.dataset.tone = isSplit ? 'info' : 'warn';
    if (!rs.length) return box;
    const R = window.DASH_REASONS, text = chipsOf(item);
    let splitShown = false;
    rs.forEach((r, i) => {
      const p = h('p', 'board-insp-why-line'), kind = r && typeof r === 'object' ? r.kind : null;
      if (isSplitReason(kind, r, text[i], item)) {
        if (splitShown) return;
        splitShown = true;
        p.append(h('strong', null, 'Split into parts. '), 'Never built itself; closes when all parts land.');
        box.append(p, splitChip(item, 'info'));
      } else if (kind === 'waits') {
        p.append(waitingChip(issues(r.waitsFor), item.url, item.waitsOn, false), '. Picks automatically once the blocker closes.');
        box.append(p);
      } else if (kind === 'you') {
        p.append(h('strong', null, isSplit ? text[i] : youGuidance(r, text[i], releaseWarning(rs, text))));
        box.append(p);
      } else if (kind === 'label') {
        p.append(h('strong', null, `${text[i]}. `), 'Remove the label below.');
        box.append(p);
      } else if (R.isStanding(r, S.ctx.text.ruleName)) {
        p.append(h('strong', null, `${text[i]}. `), 'No live benefit is stated. Release it to build it anyway.');
        box.append(p);
      } else if (kind === 'rule' && R.isNamedRule(r, S.ctx.text.ruleName)) {
        p.append(h('strong', null, `${text[i]}. `), 'Change it in ', rulesLink(), ' to queue it.');
        box.append(p);
      } else if (kind === 'parent') {
        p.append(h('strong', null, 'Waits for its parent card to land. '), 'Picks after the parent finishes.');
        box.append(p);
      } else if (kind === 'approve') {
        p.append(h('strong', null, 'Approve before build. '), 'Answer this request in Needs you.');
        box.append(p);
      } else {
        p.append(heldChip(item, r, text[i] || R.UNKNOWN_REASON, false));
        box.append(p);
      }
    });
    return box;
  }

  // External link to the issue (https/http only).
  function extLink(item) {
    if (typeof item.url !== 'string' || !/^https?:\/\//.test(item.url)) return null;
    const a = S.ctx.h('a', 'btn btn-quiet board-insp-ext', `${window.DASH_TRACKER.trackerLabel(S.d?.repo)} ↗`);
    a.href = item.url;
    a.target = '_blank';
    a.rel = 'noopener noreferrer';
    return a;
  }

  // Dependencies section: lists current dependencies (reflecting pending S.depSaid ops) and toggles depForm().
  function depsSection(item) {
    const h = S.ctx.h, t = `#${item.issue}`, sec = h('section', 'board-insp-section board-insp-deps-sec');
    const head = h('div', 'board-insp-sec-head');
    head.append(h('h4', 'board-label', 'Dependencies'));
    const open = S.dep === item.issue;
    const toggle = button('Depends on…', 'btn-quiet', 'depends', `Set the issues ${t} depends on`, () => {
      S.dep = open ? null : item.issue;
      S.depText = '';
      draw();
    });
    toggle.setAttribute('aria-expanded', String(open));
    head.append(toggle);
    sec.append(head);

    const list = h('div', 'board-insp-deps');
    const count = depList(list, item);
    if (!count && !open) list.append(h('p', 'board-from', 'No dependencies set.'));
    if (open) list.append(depForm(item));
    sec.append(list);
    return sec;
  }

  // Model Seats section: reuses seats() with Edit / Save changes labels.
  function seatsSection(item) {
    const h = S.ctx.h, sec = h('section', 'board-insp-section board-insp-seats-sec');
    const isSplit = Boolean(splitHold(item) || slicesOf(item).length);
    const mine = typeof item.repo !== 'string' || !item.repo || item.repo === S.d.repo;
    if (isSplit) {
      sec.append(h('h4', 'board-label', 'Models'), h('p', 'board-from', 'Split umbrella: not built itself. Set models on each part instead.'));
      return sec;
    }
    if (!mine || num(item.issue) === null || item.issue <= 0) return null;
    const P = projectOf(S.d.repo);
    const label = seatSummary(item, P);
    const head = h('div', 'board-insp-sec-head');
    head.append(h('h4', 'board-label', `Models · ${label === 'Project models' ? 'Project defaults' : label}`));
    sec.append(head);
    seats(sec, item, P, { editLabel: 'Edit', saveLabel: 'Save changes' });
    return sec;
  }

  // Action bar at the bottom of the inspector: Release hold / Hold / Move up / Move down / two-click Start now.
  function actsBar(col, item) {
    const h = S.ctx.h, bar = h('div', 'board-insp-acts'), t = `#${item.issue}`;
    const { mine, ordered, heldWait } = movesOf(item, col);
    const mk = (text, act, label, fn) => { const b = button(text, 'btn-quiet', act, label, fn); b.dataset.focus = `insp:${S.d.repo}:${item.issue}:${act}`; return b; };
    if (mine) {
      const label = releaseWarning(item.reasons, chipsOf(item)) || `Release hold on ${t} and move it to Up Next`;
      bar.append(mk('Release hold', 'release', label, () => release(item)));
    }
    if (col === 'queue' || heldWait) bar.append(mk('Hold', 'hold', `Hold ${t}`, () => hold(item)));
    if (ordered) {
      bar.append(mk('Move up', 'up', `Move ${t} up`, () => shift(item, -1)),
        mk('Move down', 'down', `Move ${t} down`, () => shift(item, 1)));
    }
    const sn = startOn(item);
    if (sn) {
      if (sn.dataset.act === 'now') sn.classList.add('btn-primary');
      sn.classList.add('board-insp-start');
      bar.append(sn);
    }
    return bar;
  }

  // Header row: #N link, priority/status badges, queue position, and optional external GitHub link.
  function inspHeader(col, item, inDrawer, ext) {
    const h = S.ctx.h, ctx = S.ctx, head = h('div', 'board-insp-head');
    head.append(ctx.issueLink(item));
    if (item.priority) head.append(metaChip(item.priority, item.priority === 'P0' || item.priority === 'P1' ? 'warn' : 'quiet'));
    if (item.justAdded) head.append(metaChip('just added', 'quiet'));
    if (item.followup) head.append(ctx.chip('Follow-up', 'info'));
    if (item.retried) head.append(metaChip('Retried', 'quiet'));
    if (!item.justAdded && col === 'queue' && num(item.next) !== null) head.append(h('span', 'board-from', item.next === 1 ? 'Next in queue' : `#${item.next} in queue`));
    if (ext && !inDrawer) head.append(ext);
    return head;
  }

  // Queue or Held status section (hold guidance, slice IDs, unlabel, Show the change, or queue wait tags).
  function inspStatus(body, col, item) {
    if (col === 'held') {
      body.append(holdGuidance(item));
      sliceList(body, item);
      heldWhy(body, item);
      changeView(body, item);
      return;
    }
    const qtags = S.ctx.h('div', 'board-tags');
    queueStatusTags(qtags, item, false);
    if (qtags.firstChild) body.append(qtags);
  }

  // Build the Issue Inspector content element for entry { col, item }.
  function buildInspector(entry, inDrawer = false) {
    const h = S.ctx.h, root = h('div', 'board-inspector');
    const { col, item } = entry, ext = extLink(item);
    root.dataset.issue = String(item.issue);
    root.dataset.col = col;
    const body = h('div', 'board-insp-body');
    inspStatus(body, col, item);
    statusNotices(body, item, 'insp-released');
    body.append(depsSection(item));
    const ms = seatsSection(item);
    if (ms) body.append(ms);
    if (inDrawer && ext) {
      const linkRow = h('div', 'board-acts');
      linkRow.append(ext);
      body.append(linkRow);
    }
    root.append(inspHeader(col, item, inDrawer, ext), h('h3', 'board-insp-title', item.title || 'untitled'), body, actsBar(col, item));
    return root;
  }

  // Ensure the native slide-over drawer element exists and listens for actions so S.from stays PART.
  function ensureDrawer() {
    if (drawerEl) return drawerEl;
    const h = S.ctx.h;
    const el = h('div', 'drawer board-drawer board-inspector-drawer');
    el.setAttribute('role', 'dialog');
    el.setAttribute('aria-modal', 'true');
    el.hidden = true;
    const head = h('header', 'sheet-head'), title = h('h2', null, 'Issue Inspector');
    const close = h('button', 'btn btn-quiet', 'Close');
    close.type = 'button'; close.dataset.closeOverlay = '';
    head.append(title, close);
    const body = h('div', 'sheet-body');
    el.append(head, body);
    ['click', 'input', 'change', 'keydown'].forEach((t) => el.addEventListener(t, () => { S.from = PART; }, true));
    drawerEl = el;
    return el;
  }

  function closeDrawer() {
    if (drawerEl && window.CT_OVERLAYS && window.CT_OVERLAYS.shows(drawerEl)) {
      window.CT_OVERLAYS.close(false);
    }
  }

  function bindInspector(listPane) {
    const inspIssue = (row) => Number(row.dataset.issue) || row.dataset.issue;
    listPane.addEventListener('click', (e) => {
      if (!e.target || !e.target.closest) return;
      const row = e.target.closest('.bcard');
      if (!row || !row.dataset.issue) return;
      if (e.target.closest('a, button, input, select, summary, .sel-box')) return;
      openInspector(inspIssue(row), row.dataset.col, row);
    });
    listPane.addEventListener('keydown', (e) => {
      if (e.key !== 'Enter' && e.key !== ' ') return;
      const row = e.target && e.target.closest ? e.target.closest('.bcard') : null;
      if (!row || e.target !== row || !row.dataset.issue) return;
      e.preventDefault();
      openInspector(inspIssue(row), row.dataset.col, row);
    });
  }

  // A sibling keeps inspector controls out of the draggable card and its keyboard handlers.
  function withInspector(cards) {
    const at = cards.findIndex((row) => row.matches('.bcard.is-selected'));
    if (at < 0) return cards;
    const pane = S.ctx.h('li', 'board-inspector-pane');
    pane.dataset.act = 'inspect-' + S.selected;
    pane.setAttribute('aria-label', 'Issue Inspector');
    pane.hidden = S.expanded !== S.selected;
    pane.append(buildInspector({ col: cards[at].dataset.col, item: cards[at].item }));
    cards.splice(at + 1, 0, pane);
    return cards;
  }

  function drawInspector() {
    const entry = selectedEntry();
    if (drawerEl && window.CT_OVERLAYS && window.CT_OVERLAYS.shows(drawerEl)) {
      if (!entry) { closeDrawer(); return; }
      const title = drawerEl.querySelector('.sheet-head h2');
      if (title) S.ctx.setText(title, `#${entry.item.issue} Configuration`);
      drawerEl.dataset.issue = String(entry.item.issue);
      const body = drawerEl.querySelector('.sheet-body');
      if (body) rows(body, [buildInspector(entry, true)]);
      S.ctx.textParts(drawerEl);
    }
  }

  // Select an issue and open the slide-over drawer when narrow. Returns true when a drawer was opened.
  function openInspector(issue, col, from, repo) {
    if (repo && S.d && S.d.repo && repo !== S.d.repo) {
      closeDrawer();
      return false;
    }
    const entry = findEntry(issue);
    if (!entry) {
      clearSelected();
      draw(PART);
      return false;
    }
    cleared = false;
    S.selected = entry.item.issue;
    const el = elOf(PART);
    S.expanded = from && S.expanded === S.selected ? null : S.selected;
    draw(PART);
    if (!from && el) from = revealCard(S.selected, entry.col);
    if (window.CT_OVERLAYS && el && isNarrow(el)) {
      const d = ensureDrawer();
      const title = d.querySelector('.sheet-head h2');
      const live = selectedEntry();
      if (!live) { clearSelected(); return false; }
      if (title) S.ctx.setText(title, `#${live.item.issue} Configuration`);
      d.setAttribute('aria-label', `#${live.item.issue} Configuration`);
      d.dataset.issue = String(live.item.issue);
      rows(d.querySelector('.sheet-body'), [buildInspector(live, true)]);
      S.ctx.textParts(d);
      document.querySelectorAll('#overlay-bg > .board-drawer').forEach((x) => { if (x !== d && x.hidden) x.remove(); });
      window.CT_OVERLAYS.dialog(d, 'drawer', null, from || null);
      return true;
    }
    return false;
  }

  window.DASH_APP.part('board-inspector', function (shared) {
    ({ S, num, issues, PART, elOf, hold, release, shift, button, draw, revealCard,
      unshaped, rows, projectOf, seats, seatSummary, chipsOf, splitChip, splitHold, sliceList, heldWhy,
      depList, depForm, startOn, changeView, rulesLink, waitingChip, movesOf, metaChip,
      heldChip, queueStatusTags, statusNotices, slicesOf } = shared);
    window.DASH_APP.selectQueuedIssue = (issue, col, from, repo) => openInspector(issue, col, from, repo);
    return { withInspector, isNarrow, selectedEntry, ensureSelected, drawInspector, bindInspector, closeDrawer };
  });
})();
