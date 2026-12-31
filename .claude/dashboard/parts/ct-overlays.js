// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's overlays (index.html): one slot for the strip's popovers, the modals and the drawers, so the overlay
// that opens closes the one before it; the command palette (⌘K or Ctrl+K), the Keys modal (?), the t and d keys and
// the toast stack. A modal or a drawer holds the focus: Tab and Shift+Tab stay in it, the workspace, the KPI ribbon and
// the view ribbon are inert, and the page's one-key shortcuts do nothing. An anchored popover does neither. Esc closes
// the overlay in the slot and gives the focus back to the control that opened it. index.html loads this file after
// parts/ct-shell-rules.js (the palette's entries: window.CT_SHELL) and before parts/ct-shell.js, whose start calls
// CT_OVERLAYS.start with app.js's names and the shell's go.
(() => {
  'use strict';
  const CT = window.CT_SHELL;
  if (!CT) return;
  const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';
  const FIELD = 'input, textarea, select, [contenteditable]:not([contenteditable="false"])';
  // What a modal or a drawer makes inert (the mockup's): the Top Telemetry Strip stays, as its controls open popovers.
  const BEHIND = ['workspace', 'kpi-strip', 'subribbon'];
  // The page's one-key shortcuts: the shell's 1 to 9 and n, app.js's /, and ?, t and d here.
  const KEYS = new Set(['1', '2', '3', '4', '5', '6', '7', '8', '9', 'n', '/', '?', 't', 'd']);
  // How long a toast stays (the mockup's): one with Undo stays for the time to press it.
  const TOAST_MS = 4200, UNDO_MS = 7000;
  const byId = (id) => document.getElementById(id);
  // The overlay in the slot: {kind: 'popover', 'modal' or 'drawer', el, opener: where Esc gives the focus back (a
  // control, or a function that gives it then),
  // button: the control whose aria-expanded says it is open}, or null.
  let slot = null, env = null;
  const focusables = (el) => Array.from(el.querySelectorAll(FOCUSABLE)).filter((x) => !x.closest('[hidden]'));

  // ---- the slot ----
  // The overlay in the slot, or null: one its own part hid (app.js's Preferences Close) is let go first.
  function current() {
    if (slot && slot.el.hidden) close(false);
    return slot;
  }
  // The overlay in the slot closes; back: the focus goes back to its opener, with the page scrolled to it, or, with
  // quiet (a close made by a draw, not by the user), with the page left where it is.
  function close(back, quiet = false) {
    const s = slot;
    if (!s) return;
    slot = null;
    s.el.hidden = true;
    s.el.dispatchEvent(new window.Event('ct-overlay-close'));
    env?.app?.pruneStale?.(null);
    if (s.button) s.button.setAttribute('aria-expanded', 'false');
    if (s.kind === 'drawer') s.button?.classList.remove('active');
    if (s.kind !== 'popover') {
      byId('overlay-bg').hidden = true;
      BEHIND.forEach((id) => { const el = byId(id); if (el) el.removeAttribute('inert'); });
    }
    if (back && typeof s.opener === 'function') s.opener = s.opener();
    if (back && s.opener && s.opener.isConnected) (quiet ? DASH_FOCUS.focusQuiet : DASH_FOCUS.focusInto)(s.opener);
    window.ACT_FEEDBACK?.refreshToasts?.();
  }
  function show(kind, el, opener, button) {
    slot = { kind, el, opener, button };
    el.hidden = false;
    if (button) button.setAttribute('aria-expanded', 'true');
    if (kind === 'popover') return;
    // A tip open outside el closes: the tip box (ct-base.css .tip-pop) sits above #overlay-bg (ct-shell.css .overlay-bg), and an overlay that only hid
    // the one before it (the Inspector, on Ctrl+K) leaves the tip's item connected, so nothing else closes it.
    const app = env && env.app;
    if (app && app.tipAt && !el.contains(app.tipAt)) app.closeTip();
    const bg = byId('overlay-bg');
    bg.classList.toggle('center', kind === 'modal');
    if (el.parentElement !== bg) bg.append(el);
    bg.hidden = false;
    BEHIND.forEach((id) => { const x = byId(id); if (x) x.setAttribute('inert', ''); });
  }
  // Popover el, anchored at button: fill draws it, then the focus goes to its first control. A second press of button
  // closes it. False when it closed.
  function popover(button, el, fill) {
    const was = current();
    close(false);
    if (was && was.el === el) return false;
    if (fill) fill();
    if (el.id === 'steer') {
      const { left, bottom } = button.getBoundingClientRect();
      el.style.setProperty('--chip-left', left + 'px');
      el.style.setProperty('--chip-bottom', bottom + 'px');
    }
    show('popover', el, button, button);
    const f = focusables(el)[0];
    DASH_FOCUS.focusQuiet(f);
    return true;
  }
  // A popover another part shows and hides itself (app.js's Preferences, from its button): held in the slot while it
  // shows. opener: where Esc gives the focus back (Menu, when Preferences opened from it).
  function follow(el, button, opener) {
    if (el.hidden) { if (slot && slot.el === el) close(false); return; }
    if (slot && slot.el === el) { slot.opener = opener; return; }
    close(false);
    show('popover', el, opener, button);
    const f = focusables(el)[0];
    DASH_FOCUS.focusQuiet(f);
  }
  // A followed popover (el) its own part closed (Preferences' Close): the focus goes back to its opener, as on Esc.
  function back(el) { if (slot && slot.el === el) close(true); }
  // A modal (kind 'modal', in the middle) or a drawer ('drawer', at the right) el, in #overlay-bg: the focus goes to
  // first (else its first control). Esc gives the focus back to from (the control pressed to open it), else to what had
  // the focus, but for a control in the popover it closes (a Menu item, hidden): then to that popover's opener. from
  // can be a function that gives that control when Esc is pressed: for a control a live update can draw again.
  // quiet: the focus goes in with the page left where it is (focusQuiet), not scrolled to it.
  function dialog(el, kind = 'modal', first = null, from = null, quiet = false, button = null) {
    const was = current(), had = document.activeElement, into = quiet ? DASH_FOCUS.focusQuiet : DASH_FOCUS.focusInto;
    const opener = from instanceof window.Element || typeof from === 'function' ? from : (was && (!had || had === document.body || was.el.contains(had)) ? was.opener : had);
    close(false);
    show(kind, el, opener, button);
    if (kind === 'drawer') button?.classList.add('active');
    const f = first || focusables(el)[0];
    if (f) into(f);
    else { el.tabIndex = -1; into(el); }
  }
  const shows = (el) => { const s = current(); return Boolean(s && s.el === el); };
  // Whether the overlay shown is busy with a request it cannot stop (aria-busy="true"): it stays
  // open, on Esc and on the palette (Ctrl+K or its button), which would close it and hide its progress.
  const busy = () => { const s = current(); return Boolean(s && s.el.getAttribute('aria-busy') === 'true'); };
  // Tab and Shift+Tab go round the controls of the modal or the drawer, and into it from outside.
  function trap(e, el) {
    const f = focusables(el), at = document.activeElement;
    if (!f.length) { e.preventDefault(); return; }
    const first = f[0], last = f[f.length - 1];
    if (!el.contains(at)) { e.preventDefault(); DASH_FOCUS.focusInto(e.shiftKey ? last : first); } else if (e.shiftKey && at === first) { e.preventDefault(); DASH_FOCUS.focusInto(last); } else if (!e.shiftKey && at === last) { e.preventDefault(); DASH_FOCUS.focusInto(first); }
  }

  // ---- the keys (before app.js's and the shell's own: capture) ----
  const typing = (e) => Boolean(e.target && e.target.closest && e.target.closest(FIELD));
  function onKey(e) {
    const native = document.querySelector('dialog[open]');
    if (native && !shows(native)) return;
    if (native && e.key !== 'Escape' && e.key !== 'Tab') return;
    if ((e.metaKey || e.ctrlKey) && !e.altKey && typeof e.key === 'string' && e.key.toLowerCase() === 'k') { e.preventDefault(); palette(); return; }
    const s = current();
    // Esc that closes an overlay goes no further: the page behind does not act on it too (a lane kind Rules holds, the
    // 3D View's full window).
    if (e.key === 'Escape') { if (s) { e.preventDefault(); e.stopImmediatePropagation(); if (!busy()) close(true); } return; }
    if (s && s.kind !== 'popover') {
      // A shortcut is a default no other handler acts on (app.js's keys and the shell's skip a key with it).
      if (e.key === 'Tab') trap(e, s.el);
      else if (KEYS.has(e.key) && !typing(e)) e.preventDefault();
      return;
    }
    globalShortcut(e);
  }
  function globalShortcut(e) {
    if (e.ctrlKey || e.altKey || e.metaKey || e.defaultPrevented || typing(e)) return;
    const act = { '?': keys, t: () => pref('theme', 'Theme'), d: () => pref('density', 'Density') }[e.key];
    if (!act) return;
    e.preventDefault();
    act();
  }
  // A click outside the popover in the slot and its button closes it. A click in an overlay that has just closed (a
  // Menu item that opened another) does not.
  function onOutside(e) {
    const s = current(), t = e.target;
    if (!s || s.kind !== 'popover' || !t || !t.isConnected || (t.closest && t.closest('[hidden]'))) return;
    if (!s.el.contains(t) && !(s.button && s.button.contains(t))) close(false);
  }

  // ---- the Keys modal, the t and d keys and the toasts ----
  // from: the control pressed to open it, if any (where Esc gives the focus back).
  function keys(from = null) { dialog(byId('keys'), 'modal', null, from); }
  // Theme or Density changed to the next one, as Preferences changes it (app.js's change: it saves it), and said.
  function pref(name, said) {
    const app = env.app, to = CT.toggled(name, app.prefs[name]);
    app.change(() => { app.prefs[name] = to; });
    app.drawCustomize();
    toast(`${said}: ${to[0].toUpperCase()}${to.slice(1)}`);
  }
  // Toasts stack on the right, at the top when the decision dock shows. text: a text, or a node text.fill drew; undo: its action
  // button callback (labelled actionLabel, default 'Undo'). It goes after TOAST_MS, or by default UNDO_MS with an action.
  function toast(text, tone = 'ok', undo = null, duration = undo ? UNDO_MS : TOAST_MS, actionLabel = 'Undo') {
    const stack = byId('toast-stack'), h = env.app.h;
    if (!stack) return null;
    const el = h('div', `toast ${tone}`);
    el.append(text instanceof window.Node ? text : h('span', null, text));
    if (typeof undo === 'function') {
      const b = h('button', 'btn btn-quiet', actionLabel);
      b.type = 'button';
      b.addEventListener('click', () => { b.disabled = true; el.remove(); undo(); });
      el.append(b);
    }
    stack.append(el);
    window.setTimeout(() => { if (el.isConnected) el.remove(); }, duration);
    return el;
  }
  // Persistent/updatable toast for ACT_FEEDBACK (parts/act-feedback.js): updates count/bar in place when tone matches.
  function actionToast(opts) {
    const stack = byId('toast-stack'), h = env?.app?.h;
    if (!stack || !h) return null;
    const tone = opts.tone || 'ok';
    const reuse = opts.el && opts.el.isConnected && opts.el.dataset.afTone === tone && tone === 'run';
    let el = reuse ? opts.el : (opts.el && opts.el.isConnected ? opts.el : h('div'));
    if (reuse) {
      const b = el.querySelector('b'), s = el.querySelector('small'), bar = el.querySelector('.mk-bar > i');
      if (b) b.textContent = opts.title || '';
      if (s) { s.replaceChildren(); env.app.fill(s, opts.detail || '', null, new Set(), 'notes'); }
      if (bar && typeof opts.pct === 'number' && Number.isFinite(opts.pct)) {
        bar.style.width = `${Math.max(0, Math.min(100, opts.pct))}%`;
      }
      return el;
    }
    el.className = `toast ${tone}`;
    el.dataset.afTone = tone;
    el.setAttribute('role', tone === 'bad' ? 'alert' : 'status');
    el.replaceChildren();
    if (tone === 'run') {
      const ring = h('i', 'af-ring');
      ring.setAttribute('aria-hidden', 'true');
      el.append(ring);
    }
    const body = h('span', 'af-t');
    body.append(h('b', null, opts.title || ''));
    if (opts.detail) { const s = h('small'); env.app.fill(s, opts.detail, null, new Set(), 'notes'); body.append(s); }
    if (typeof opts.pct === 'number' && Number.isFinite(opts.pct)) {
      const bar = h('span', 'mk-bar'), fill = h('i');
      fill.style.width = `${Math.max(0, Math.min(100, opts.pct))}%`;
      bar.append(fill);
      body.append(bar);
    }
    el.append(body);
    if (typeof opts.show === 'function') {
      const b = h('button', 'btn btn-quiet', 'Show');
      b.type = 'button';
      b.addEventListener('click', (e) => { e.stopPropagation(); opts.show(); });
      el.append(b);
    }
    if (opts.action && typeof opts.action.run === 'function') {
      const b = h('button', 'btn btn-quiet', opts.action.label || 'Open');
      b.type = 'button';
      b.addEventListener('click', () => { b.disabled = true; el.remove(); opts.action.run(); });
      el.append(b);
    }
    if (opts.closeable) {
      const x = h('button', 'btn btn-quiet', '✕');
      x.type = 'button';
      x.setAttribute('aria-label', 'Close');
      x.addEventListener('click', () => { el.remove(); if (typeof opts.onClose === 'function') opts.onClose(); });
      el.append(x);
    }
    if (!el.isConnected) stack.append(el);
    if (el._afTimer) { window.clearTimeout(el._afTimer); el._afTimer = null; }
    const dur = typeof opts.duration === 'number' ? opts.duration : (opts.action?.label === 'Undo' ? UNDO_MS : 0);
    if (dur > 0) {
      el._afTimer = window.setTimeout(() => { el._afTimer = null; if (el.isConnected) el.remove(); }, dur);
    }
    return el;
  }

  // ---- the command palette ----
  // hits: the entries found; at: the one marked; all: every entry, read as the palette opens.
  let hits = [], at = 0, all = CT.PALETTE;
  // from: the control pressed to open it, if any (where Esc gives the focus back).
  function palette(from = null) {
    if (busy()) return;
    const input = byId('cmdk-in');
    input.value = '';
    all = entries();
    find('');
    dialog(byId('cmdk'), 'modal', input, from);
  }
  function scopedPart(app, id) {
    const m = app.modules.get(id), d = app.partData(id);
    return m && d ? app.shownData(m, d) : d;
  }
  function steeredProject(app, board, repos) {
    const machine = app.machinePart ? app.machinePart() : null;
    const repo = (board && typeof board.repo === 'string' && board.repo) || repos[0] || null;
    const list = machine && Array.isArray(machine.projects) ? machine.projects : [];
    const proj = list.find((p) => p && p.repo === repo)
      || (repo ? { repo, state: board?.state, mode: board?.control?.mode } : null);
    return proj ? { ...proj, unpushed: board && board.repo === proj.repo ? board.unpushed : null } : null;
  }
  function blockedNeeds(needsD) {
    const cards = needsD?.cards;
    if (!cards || typeof cards !== 'object') return [];
    const arr = (v) => (Array.isArray(v) ? v : []);
    return [...arr(cards.waiting), ...arr(cards.blocked)];
  }
  // The views, cards across belt/needs/queue/held/landed (scoped to Show), Rules groups and quick actions.
  function entries() {
    const app = env.app, groups = window.DASH_APP.ruleGroups;
    const bd = app.lacks?.('board') ? null : app.partData('board');
    const board = bd ? app.project(bd) : null;
    const repos = app.repoNames ? app.repoNames() : [];
    const terminalsOn = Boolean(!app.terminalsOn || app.terminalsOn());
    const base = terminalsOn ? CT.PALETTE : CT.PALETTE.filter((e) => e.dest !== 'terminal');
    const upd = env.update;
    const cu = upd && typeof upd.cu === 'function' ? upd.cu() : null;
    const me = upd && typeof upd.me === 'function' ? upd.me() : null;
    const updItems = cu && window.UPDATE_RULES && typeof window.UPDATE_RULES.paletteEntriesOf === 'function'
      ? window.UPDATE_RULES.paletteEntriesOf(cu, { me })
      : [];
    return CT.paletteEntries(base, {
      belt: scopedPart(app, 'belt')?.cards,
      blocked: blockedNeeds(scopedPart(app, 'needs')),
      queue: board?.queue,
      held: board && Array.from(window.DASH_APP.heldIssues(board).values()),
      landed: scopedPart(app, 'landed')?.cards,
      repos,
      steered: steeredProject(app, board, repos),
      terminalsOn,
      machineState: app.machineState ? app.machineState() : null,
    }, groups?.list, app.issueLabel).concat(updItems);
  }
  function find(q) { hits = CT.paletteHits(all, q); at = 0; paint(); }
  // An entry's text is drawn by the Board's shared text part (app-text.js fill: a `code` span shows as code); a card's
  // is its label (as issueLink draws it, with no link inside the button) and its title.
  function paint() {
    const { h, fill } = env.app, list = byId('cmdk-list');
    list.replaceChildren(...hits.map((e, i) => {
      const b = h('button', `btn btn-quiet cmdk-item${i === at ? ' cmdk-active' : ''}`), text = h('span');
      b.type = 'button'; b.dataset.cmd = String(i);
      if (typeof e.ref === 'string') text.append(h('span', 'issue', e.ref), ' ');
      fill(text, typeof e.ref === 'string' ? e.title : e.label, null, new Set(), 'declined');
      if (typeof e.hint === 'string' && e.hint) {
        const meta = h('span', 'cmdk-meta');
        meta.append(h('span', 'ct-mono ct-muted cmdk-hint', e.hint), h('span', 'chip chip-quiet', e.group));
        b.append(text, meta);
      } else {
        b.append(text, h('span', 'chip chip-quiet', e.group));
      }
      return b;
    }));
    if (!hits.length) list.append(h('p', 'ct-muted cmdk-none', 'No view, card, rule group or action matches.'));
    byId('cmdk-count').textContent = `${hits.length} ${hits.length === 1 ? 'match' : 'matches'}`;
    const on = list.querySelector('.cmdk-active');
    if (on && typeof on.scrollIntoView === 'function') on.scrollIntoView({ block: 'nearest' });
  }
  function mark(i) {
    at = i;
    byId('cmdk-list').querySelectorAll('.cmdk-item').forEach((b, j) => b.classList.toggle('cmdk-active', j === at));
  }
  const focusRow = (row) => {
    if (!row) return;
    row.tabIndex = -1;
    if (typeof row.scrollIntoView === 'function') row.scrollIntoView({ block: 'center' });
    DASH_FOCUS.focusQuiet(row);
  };
  const ACTS = {
    theme: () => pref('theme', 'Theme'),
    density: () => pref('density', 'Density'),
    account: () => byId('btn-account').click(),
    pulse: () => window.open('/pulse', '_blank', 'noopener'),
    scope: (e) => env.app.setProject(e.repo || null),
    'project-toggle': (e) => env.pauseProject?.(e.repo, e.doAct),
    'machine-toggle': (e) => env.pauseMachine?.(e.doAct),
    'update-details': () => { const u = env.update; if (u) u.act('details', u.cu(), null); else env.go('telemetry', 'health'); },
    'update-versions': () => { const u = env.update; if (u) u.act('versions', u.cu(), null); else env.go('telemetry', 'health'); },
    'update-check': () => { const u = env.update; if (u) u.act('check', u.cu(), null); },
    'update-apply-idle': () => { const u = env.update; if (u) u.act('apply-idle', u.cu(), null); },
    'update-retry': () => { const u = env.update; if (u) u.act('retry', u.cu(), null); },
    'update-cancel': () => { const u = env.update; if (u) u.act('cancel', u.cu(), null); },
    'update-sync-board': () => { const u = env.update; if (u) u.act('sync-board', u.cu(), null); },
    'update-unpin': () => { const u = env.update; if (u) u.act('unpin', u.cu(), null); },
    'terminal-open': (e) => env.go('terminal', null, true, false, { open: e.open, repo: e.repo }),
    'push-landed': (e) => {
      env.go('live', 'push');
      const secs = Array.from(document.querySelectorAll('.board-pushes > section.board-push'));
      const sec = (e.repo && secs.find((x) => x.dataset.repo === e.repo)) || secs[0] || byId('panel-board-push');
      const btn = sec && sec.querySelector('button[data-act="push-landed"]');
      if (btn) {
        if (typeof btn.scrollIntoView === 'function') btn.scrollIntoView({ block: 'center' });
        DASH_FOCUS.focusInto(btn);
      }
    },
  };
  function openNeeds(e) {
    env.showDock?.(true);
    const dock = byId('action-dock');
    const findNeeds = () => dock && Array.from(dock.querySelectorAll('li[data-card], li[data-key]')).find((x) =>
      x.dataset.card === `${e.repo}\n${e.card}` || x.dataset.key === `waiting:${e.card}` || x.dataset.key === `blocked:${e.card}`);
    let row = findNeeds();
    if (!row && dock) {
      const more = dock.querySelectorAll('[data-group="blocked"] .show-more button');
      if (more.length) { more[more.length - 1].click(); row = findNeeds(); }
    }
    if (row && row.closest('[data-dock-off]')) { env.showDock?.(true, 'all'); row = findNeeds(); }
    focusRow(row);
  }
  function focusQueuedCard(e) {
    window.DASH_APP.selectQueuedIssue?.(e.issue, e.col, null, e.repo);
  }
  function inspectLanded(e) {
    const findLanded = () => Array.from(document.querySelectorAll('#panel-landed [data-key]')).find((x) => x.dataset.key === e.landed);
    let row = findLanded();
    if (!row) {
      const more = document.querySelectorAll('#panel-landed .show-more button');
      if (more.length) { more[more.length - 1].click(); row = findLanded(); }
    }
    row?.querySelector('button[data-act="inspect"]')?.click();
  }
  // Entry e of the palette: close first (focus back to opener), then run the action or navigate and focus its target.
  function run(e) {
    if (!e) return;
    close(true);
    if (e.act) { ACTS[e.act]?.(e); return; }
    if (e.section === 'needs') { openNeeds(e); return; }
    const groups = window.DASH_APP.ruleGroups;
    env.go(e.dest, e.sub, true, false, null, e.audit ? { view: e.sub, audit: e.audit, list: null } : null);
    if (e.set && groups) groups.show(e.set);
    if (e.col === 'queue' || e.col === 'held') { focusQueuedCard(e); return; }
    if (e.landed) { inspectLanded(e); return; }
    const row = e.card && Array.from(document.querySelectorAll('#grid [data-key]')).find((x) => x.dataset.key === e.card);
    if (row && typeof row.scrollIntoView === 'function') row.scrollIntoView({ block: 'center' });
  }
  function onPaletteKey(e) {
    const by = { ArrowDown: 1, ArrowUp: -1 }[e.key];
    if (by) { e.preventDefault(); if (hits.length) { at = (at + by + hits.length) % hits.length; paint(); } } else if (e.key === 'Enter') { e.preventDefault(); run(hits[at]); }
  }

  // given: {app: app.js's names (DASH_APP.core), go(dest, sub): the shell's move to a view}.
  function start(given) {
    env = given;
    document.addEventListener('keydown', onKey, true);
    document.addEventListener('click', onOutside);
    byId('overlay-bg').addEventListener('click', (e) => { if (e.target.closest('[data-close-overlay]')) close(true); });
    byId('btn-cmdk').addEventListener('click', () => palette(byId('btn-cmdk')));
    byId('cmdk-in').addEventListener('input', () => find(byId('cmdk-in').value));
    byId('cmdk-in').addEventListener('keydown', onPaletteKey);
    const list = byId('cmdk-list');
    list.addEventListener('click', (e) => { const b = e.target.closest('[data-cmd]'); if (b) run(hits[Number(b.dataset.cmd)]); });
    list.addEventListener('mouseover', (e) => { const b = e.target.closest('[data-cmd]'); if (b && Number(b.dataset.cmd) !== at) mark(Number(b.dataset.cmd)); });
  }
  window.CT_OVERLAYS = { start, popover, follow, back, dialog, close, shows, keys, palette, toast, actionToast,
    go: (dest, sub, push, auto, openParams, set) => env?.go?.(dest, sub, push, auto, openParams, set),
    showDock: (on, filter) => env?.showDock?.(on, filter),
    showPulse: () => env?.showPulse?.(),
    projectOnly: () => env?.app?.projectOnly?.() || '',
    currentRepo: () => env?.app?.projectOnly?.() || env?.app?.param?.('repo') || env?.app?.partData?.('tests')?.repo || '',
    setProject: (repo) => env?.app?.setProject?.(repo),
    refreshTests: (repo) => env?.app?.askTests?.(repo),
    refreshHeals: (repo) => env?.app?.askHeals?.(repo),
    issueLink: (item, repo) => env?.app?.issueLink?.(item, repo),
    focusQueuedCard, kind: () => { const s = current(); return s ? s.kind : null; } };
})();
