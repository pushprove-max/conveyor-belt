// SPDX-License-Identifier: Apache-2.0
// The Health panel's tabs (panels/health.js, which asks for it by name: DASH_APP.use; on index.html, Telemetry's Health
// Status, AI CLIs, Performance and Machine Tuning views pick the tab, with no tab bar of the panel's own): Status, the panel's checks,
// Performance (parts/health-perf.js), and Machine tuning, the settings of a machine that slow down tools, hooks and tests (GET tuning[?target=local]:
// dashboard.sh --tuning, {target, localAvailable, host, os, summary, scannedMs, command, items, fine}, conveyor/lib/tuning.sh
// gives each item's fields; command is the scan as the server ran it). The reading is made only when the owner opens
// the tab, picks a target with no reading and no failed read yet, or clicks Check again, never with the live feed: a
// target whose read failed is read again only by Check again (want()). The tab open, each target's reading and the items the owner
// checked are kept here, through the panel's redraws. An item is checked by default only when its defaultChecked is
// true (Ready to fix); a trade-off item (Opt-in) only when the owner checks it. Copy agent prompt puts on the clipboard
// a prompt for a coding agent: the checked items, the safety rules, the unchecked items as "do not apply", and a
// reading before and after by the same command.
(() => {
  'use strict';
  const TABS = [['status', 'Status'], ['clis', 'AI CLIs'], ['perf', 'Performance'], ['tuning', 'Machine tuning']];
  const TARGETS = [['host', 'Build machine'], ['local', 'This machine']];
  const BADGE_KIND = { 'needs sudo': 'warn', reboot: 'warn', security: 'warn', battery: 'quiet' };
  const S = { tab: 'status', target: 'host', preview: false, fine: false, one: false };
  const blank = () => ({ busy: false, data: null, error: null, sel: new Map() });
  const R = { host: blank(), local: blank() };
  const text = (x) => (typeof x === 'string' ? x.trim() : '');
  // The owner's check is kept for the change itself, not only its id: a new reading of an id whose steps or risk changed
  // (a services item that now names one more service) is a change the owner has not checked.
  const key = (it) => JSON.stringify([it.id, text(it.promptStep), text(it.risk)]);
  // An item is checked as the owner set it, else by its defaultChecked.
  const on = (r, it) => (r.sel.has(key(it)) ? r.sel.get(key(it)) : it.defaultChecked === true);
  // The reading as the view draws it, or null for a reply of another shape: the prompt needs its command. An item needs
  // an id and a title; the first item of an id is kept, as an id names one item of the reading.
  function reading(x) {
    if (!x || typeof x !== 'object' || !text(x.command) || !Array.isArray(x.items) || !Array.isArray(x.fine)) return null;
    const seen = new Set();
    const items = x.items.filter((it) => {
      if (!it || typeof it !== 'object' || !text(it.id) || !text(it.title) || seen.has(it.id)) return false;
      seen.add(it.id);
      return true;
    }).map((it) => ({ ...it, badges: Array.isArray(it.badges) ? it.badges.filter((b) => typeof b === 'string' && b) : [] }));
    return { ...x, items, fine: x.fine.filter((f) => f && typeof f === 'object' && text(f.title)) };
  }
  // Keeps only the owner's checks of the items in reading d: a check the Board dropped for a changed item stays dropped
  // when a later reading has the old steps again.
  const prune = (r, d) => {
    const now = new Set(d.items.map(key));
    Array.from(r.sel.keys()).forEach((k) => { if (!now.has(k)) r.sel.delete(k); });
  };
  // Reads target's tuning; the caller draws the panel again. With again (Check again), the server scans the machine
  // afresh (fresh=1), not giving the reading it kept, which may be from before the owner changed a setting.
  function read(target, ctx, again = false) {
    const r = R[target];
    if (r.busy) return;
    r.busy = true; r.error = null;
    const q = [target === 'local' ? 'target=local' : '', again ? 'fresh=1' : ''].filter(Boolean).join('&');
    window.fetch(q ? `tuning?${q}` : 'tuning')
      .then((x) => (x.ok ? x.json() : x.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${x.status}`)))))
      .then((x) => { r.data = reading(x); r.error = r.data ? null : 'the reply is not a machine tuning reading'; if (r.data) prune(r, r.data); },
        (e) => { r.error = e && e.message ? e.message : 'no answer'; r.data = null; })
      .then(() => { r.busy = false; ctx.redraw(); });
  }
  // Reads the target's tuning when it has neither a reading nor a failed read yet (Check again retries a failed read).
  const want = (target, ctx) => { const r = R[target]; if (!r.data && !r.error) read(target, ctx); };
  // Gives the keyboard focus to tab `to` of the bar box, after a redraw removed the element that had it.
  const focusTab = (ctx, box, to) => {
    const again = box && Array.from(box.querySelectorAll('.metrics-tab')).find((x) => x.dataset.tab === to);
    ctx.focusQuiet(again);
  };
  // A bar of tabs as the Metrics panel's (.metrics-tabs): pick(id) is called on a click, or an arrow key, Home or End.
  function bar(ctx, label, list, now, pick) {
    const box = ctx.h('div', 'metrics-tabs');
    box.setAttribute('role', 'tablist');
    box.setAttribute('aria-label', label);
    list.forEach(([id, said], i) => {
      const b = ctx.h('button', 'metrics-tab', said);
      b.type = 'button';
      b.setAttribute('role', 'tab');
      b.setAttribute('aria-selected', String(id === now));
      b.tabIndex = id === now ? 0 : -1;
      b.dataset.tab = id;
      const go = (to, e) => {
        const tabs = e.currentTarget.closest('.metrics-tabs');
        pick(to);
        focusTab(ctx, tabs, to);
      };
      b.addEventListener('click', (e) => go(id, e));
      b.addEventListener('keydown', (e) => {
        const to = { ArrowRight: i + 1, ArrowLeft: i - 1, Home: 0, End: list.length - 1 }[e.key];
        if (to === undefined) return;
        e.preventDefault();
        go(list[(to + list.length) % list.length][0], e);
      });
      box.append(b);
    });
    return box;
  }
  const keyed = (n, key) => { n.dataset.key = key; return n; };
  // The panel's parts under its tab bar: Status, AI CLIs, the Performance view (parts/health-perf.js,
  // which el, the panel's element, tells whether the panel is in view) or the Machine tuning view. Leaving Performance
  // stops its live reads at once, before the panel is drawn again. Performance's machine switcher has the same targets;
  // its local bottleneck callout opens Machine tuning on the machine it read (tune), and the focus goes to the Machine
  // tuning tab of the panel (S.el), as a click on that tab gives it: the redraw removes the callout's button.
  // On index.html the view in view picks the tab (window.CT_SHELL.healthTab, of the view parts/ct-shell.js puts on the
  // page's root), and the view ribbon is the tab bar: null on a page with no v2 shell, which keeps the panel's own tab bar.
  const viewTab = () => {
    const r = document.documentElement.dataset;
    return window.CT_SHELL && r.ctDest !== undefined ? window.CT_SHELL.healthTab(r.ctDest, r.ctSub) : null;
  };
  // On index.html the callout opens Telemetry's Machine Tuning view in place (the shell reads the address again at
  // popstate), on the machine read, with the focus on that view's button.
  function tuneView(ctx, target) {
    S.target = target;
    window.history.pushState(null, '', window.CT_SHELL.addressOf(window.location.href, 'telemetry', 'tuning'));
    window.dispatchEvent(new window.PopStateEvent('popstate'));
    const b = document.getElementById('sub-tuning');
    ctx.focusInto(b);
  }
  function readAge(ctx, at) {
    const age = ctx.h('span', 'row-meta', 'Read ');
    age.append(ctx.since(at, ' ago'));
    return age;
  }
  const perf = () => window.DASH_APP.use('health-perf', { bar, button, readAge, targets: TARGETS, tune: (ctx, target) => {
    if (viewTab()) { tuneView(ctx, target); return; }
    open(ctx, 'tuning', target);
    focusTab(ctx, S.el && S.el.querySelector('.metrics-tabs[aria-label="Health"]'), 'tuning');
  } });
  // Sets the tab (on Machine tuning, of the target given, else of the one picked last); open() then draws the panel
  // again, and the panel's draw on index.html (tabbed) sets the tab of the view with no second draw.
  function show(ctx, id, target = S.target) {
    S.tab = id;
    if (id !== 'perf') perf().leave();
    if (id !== 'clis') window.DASH_APP.use('health-clis', {}).leave();
    if (id === 'tuning') { S.target = target; want(target, ctx); }
  }
  function open(ctx, id, target = S.target) { show(ctx, id, target); ctx.redraw(); }
  // one: Health's reading says the Board runs on the one machine (host.local), so there is no build machine to pick.
  function tabbed(ctx, status, el, one = false, cache, records) {
    S.el = el; S.one = one;
    const fixed = viewTab();
    if (fixed && fixed !== S.tab) show(ctx, fixed);
    const tabs = fixed ? [] : [keyed(bar(ctx, 'Health', TABS, S.tab, (id) => open(ctx, id)), 'tabs')];
    const shown = { clis: () => [keyed(window.DASH_APP.use('health-clis', {}).view(ctx, cache, button), 'clis')],
      tuning: () => [keyed(view(ctx), 'tuning')], perf: () => [keyed(perf().view(ctx, el, records), 'perf')] }[S.tab];
    return [...tabs, ...(shown ? shown() : status)];
  }
  const button = (ctx, said, fn, off = false) => {
    const b = ctx.h('button', 'btn btn-quiet', said);
    b.type = 'button'; b.disabled = off;
    b.addEventListener('click', fn);
    return b;
  };
  // A text of the reading drawn as a review finding's text is (ctx.text.fill): code in backticks is a code span.
  const said = (ctx, el, s) => ctx.text.fill(el, s, null, new Set(), 'finding');
  // One item: its checkbox and title, its badges, then Found, Benefit and Risk.
  function row(ctx, r, it) {
    const h = ctx.h, li = keyed(h('li', 'tuning-item'), `tuning:${it.id}`), head = h('div', 'finding-head'), label = h('label', 'tuning-title');
    const box = h('input');
    box.type = 'checkbox'; box.checked = on(r, it); box.dataset.id = it.id;
    box.addEventListener('change', (e) => { r.sel.set(key(it), e.currentTarget.checked); ctx.redraw(); });
    label.append(box, said(ctx, h('span'), text(it.title)));
    head.append(label, ...it.badges.map((b) => ctx.chip(b, BADGE_KIND[b] || 'quiet')));
    const dl = h('dl', 'tuning-said');
    [['Found', it.found], ['Benefit', it.benefit], ['Risk', it.risk]].forEach(([k, v]) => {
      if (text(v)) dl.append(h('dt', null, k), said(ctx, h('dd', k === 'Risk' && it.riskHigh === true ? 'tuning-risk-high' : null), text(v)));
    });
    li.append(head, dl);
    return li;
  }
  function group(ctx, r, title, note, list) {
    if (!list.length) return [];
    const ul = keyed(ctx.h('ul', 'tuning-list'), `list:${title}`);
    ul.append(...list.map((it) => row(ctx, r, it)));
    return [ctx.h('h3', 'group-title', title), ...(note ? [ctx.h('p', 'row-meta', note)] : []), ul];
  }
  // The agent's prompt: the checked items, the safety rules, the unchecked items as "do not apply", and a reading before
  // the first item and after each item, so a change that makes a value worse is undone before the next one hides it.
  function prompt(r) {
    const d = r.data, picked = d.items.filter((it) => on(r, it)), skipped = d.items.filter((it) => !on(r, it));
    const where = S.target === 'local' ? 'this machine' : `the build machine${text(d.host) ? ` (${text(d.host)})` : ''}`;
    const L = [`Tune ${where}${text(d.os) ? `, OS ${text(d.os)}` : ''}, so that tools, hooks and tests run faster. Machine tuning found the settings below.`,
      '',
      'Safety rules:',
      '- Make only the changes under "Apply". Do not make a change under "Do not apply".',
      '- Before you change a file, make a backup copy of it beside it, and tell the user its path.',
      '- Write each changed file atomically: write a temporary file in the same folder, then move it over the old file.',
      '- Never restart or stop conveyor-machine.service while Conveyor runs cards. If a change needs a restart, ask the user when to do it.',
      '- Never stop, restart or remove an active Conveyor card worktree or a running test slot.',
      '- Ask the user before each command that needs sudo, and before a reboot.',
      '- If a step fails, or the machine is not as the item says, stop and tell the user.',
      '- If a change makes a measured value worse, undo it at once.',
      '',
      `Before you change anything: run \`${text(d.command)}\` on ${where} and keep its output as the reading before.`,
      '',
      'Apply:'];
    picked.forEach((it, i) => {
      L.push(`${i + 1}. ${text(it.title)} (${it.id})`);
      [['Found', it.found], ['Measured', it.metric], ['Benefit', it.benefit], ['Risk', it.risk], ['Steps', it.promptStep]].forEach(([k, v]) => { if (text(v)) L.push(`   ${k}: ${text(v)}`); });
      if (it.badges.length) L.push(`   Badges: ${it.badges.join(', ')}`);
    });
    if (!picked.length) L.push('- None.');
    L.push('', 'Do not apply (the user did not pick these):');
    if (skipped.length) skipped.forEach((it) => L.push(`- ${text(it.title)} (${it.id})`));
    else L.push('- None.');
    L.push('', `Apply the items one at a time, in order. After each item: run \`${text(d.command)}\` again and compare it with the last reading. If a measured value got worse, undo that item at once, before the next item, and keep the last reading from before that item as the last reading for the next item. Otherwise the new reading is the last reading for the next item.`,
      '', 'At the end, for each item you applied, give the user its verdict: Improved, Unchanged or Reverted (you undid it because a measured value got worse), with its measured value before and after that item. Say if it waits for a reboot.');
    return L.join('\n');
  }
  // The Machine tuning view of the target picked.
  function view(ctx) {
    const h = ctx.h, r = R[S.target], box = h('div', 'tuning');
    const head = h('div', 'tuning-head');
    head.append(ctx.chip('Mechanical · $0', 'quiet'));
    // The switcher shows when a reading says the host file names a build machine, and when the build machine gave no
    // reading: this machine's read runs apart from it. A reading of this machine that says no build machine hides it,
    // and so does Health's reading of one machine (S.one), as a failed read there is of the one machine.
    const two = [R.host, R.local].filter((x) => x.data).map((x) => x.data.localAvailable === true);
    if (two.includes(true) || (R.host.error && !S.one && !two.includes(false))) {
      head.append(keyed(bar(ctx, 'Machine', TARGETS, S.target, (id) => { S.target = id; want(id, ctx); ctx.redraw(); }), 'targets'));
    }
    head.append(button(ctx, 'Check again', () => { read(S.target, ctx, true); ctx.redraw(); }, r.busy));
    box.append(head);
    const where = S.target === 'local' ? 'this machine' : 'the build machine';
    if (r.busy) { box.append(h('p', 'work-state', `Reading the settings of ${where}…`)); return box; }
    if (r.error) { box.append(h('p', 'work-state', `The Board could not read the machine tuning: ${r.error}`)); return box; }
    if (!r.data) return box;
    const d = r.data;
    head.append(readAge(ctx, d.readAt));
    if (text(d.summary)) box.append(said(ctx, h('p', 'row-meta'), text(d.summary)));
    if (d.items.length) {
      const acts = h('div', 'tuning-acts');
      acts.append(button(ctx, 'Safe defaults', () => { r.sel.clear(); ctx.redraw(); }),
        button(ctx, 'Select all', () => { d.items.forEach((it) => r.sel.set(key(it), true)); ctx.redraw(); }),
        button(ctx, 'Clear', () => { d.items.forEach((it) => r.sel.set(key(it), false)); ctx.redraw(); }));
      box.append(acts);
    }
    box.append(...group(ctx, r, 'Ready to fix', null, d.items.filter((it) => it.defaultChecked === true)),
      ...group(ctx, r, 'Opt-in', 'Each of these has a trade-off. Check one only when you accept its risk.', d.items.filter((it) => it.defaultChecked !== true)));
    if (d.fine.length) {
      const fold = h('details', 'checks-fine'), ul = h('ul', 'tuning-fine');
      fold.open = S.fine;
      fold.addEventListener('toggle', (e) => { S.fine = e.currentTarget.open; });
      ul.append(...d.fine.map((f) => h('li', null, `${text(f.title)}${text(f.metric) ? `: ${text(f.metric)}` : ''}`)));
      fold.append(h('summary', null, `${d.fine.length} ${d.fine.length === 1 ? 'check' : 'checks'} fine`), ul);
      box.append(keyed(fold, 'tuning-fine'));
    }
    // With no item to fix too: Copy then has nothing to copy (turned off), as when the owner checks none.
    const n = d.items.filter((it) => on(r, it)).length;
    // The prompt as rows with its Copy (textRows): the Copy stays in view, the rows go in the Preview prompt fold.
    const rows = ctx.textRows(prompt(r), 'tuning-prompt', `Copy agent prompt (${n} selected)`), lines = rows.querySelector('.text-rows');
    rows.querySelector('.output-copy').disabled = n === 0;
    const pre = h('details', 'tuning-preview');
    pre.open = S.preview;
    pre.addEventListener('toggle', (e) => { S.preview = e.currentTarget.open; });
    pre.append(h('summary', null, 'Preview prompt'), lines);
    head.append(rows);
    box.append(keyed(pre, 'tuning-preview'));
    return box;
  }
  // wake(el): the panel's tick, which starts the Performance tab's live reads again when they may run. bare(ctx, el,
  // said): the panel with no reading, or one that failed: said is the Status tab's, and Performance and Machine tuning
  // read their own data all the same; no check is drawn, so none is failing (the Telemetry badge, parts/ct-shell.js),
  // and no Snapshot row is drawn, so the panel's tick (app-feed.js ticks it in these states too) has none to age.
  // bar: the tab bar, also the Self-heals tab's sub-tabs (parts/heals-docs.js).
  function away() {
    perf().stop();
    window.DASH_APP.use('health-clis', {}).leave();
  }
  // wake(el, ctx): starts the Performance tab's live reads and any deferred CLI Accounts inventory fetch when shown.
  window.DASH_APP.part('health-tuning', () => ({ tabbed, bar, wake: (el, ctx) => {
    perf().wake(el);
    window.DASH_APP.use('health-clis', {}).wakeAccts(el, ctx);
  }, away, bare: (ctx, el, said) => {
    ctx.patch(el, tabbed(ctx, [said], el)); el.dataset.faults = '0'; el.dataset.faultCount = '0'; delete el.dataset.snapOldAt;
  } }));
})();
