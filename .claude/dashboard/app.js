// SPDX-License-Identifier: Apache-2.0
// The Conveyor dashboard's core: the panel frame, the layout the owner arranges, motion and the data refresh, with
// its parts in parts/app-*.js (core(), below).
// It knows no panel. A panel is one file in panels/ that calls DASH_APP.panel({...}) and one entry in
// panels/index.js; it is handed its own part of data.js (`panels.<id>`, written by .claude/scripts/dashboard.sh)
// and nothing else. Everything a source wrote reaches the page as text, never as markup.
// The page has tabs, Overview (what reports and what changes the loop), 3D View, Rules, Tests, Self-heals and Benchmarks; a panel states its tab
// and is drawn only on it, and each tab keeps its own layout. A panel states its default length in rows (`rows`, a
// number or 'all'); the owner sets it with the handle on its lower edge (or its keyboard), a longer list scrolls inside the
// body under a head that stays, and the panel says "6 of 23" with one control to show all. The panels are in one
// column, in the layout's order (parts/ct-shell.js and ct-shell.css lay out index.html).
(function () {
  'use strict';
  // The layout of each tab, density, theme, time and date, in this browser only. The suffix -2 came with the Overview
  // and Rules pages: each browser starts once from their defaults.
  const STORE_KEY = 'conveyor-board-layout-2';
  const TAB_KEY = 'conveyor-board-tab';        // the tab in view last
  const SEEN_KEY = 'conveyor-board-seen';     // the "Needs you" items already shown once
  const TIME_SENT_KEY = 'conveyor-board-time-sent';  // '1' once the server saved this browser's Time; 'change': a change not saved yet
  // Terminal first (embedded /terminal, shown while terminals are on); then Overview, the live page where the owner
  // sees a thing and acts on it, with 3D View, the one to look at rather than act on, beside it (#87); then Rules,
  // each thing set once; then Tests, the test files and the test limits (#520); then Self-heals, the self-heals list
  // (#1562); then Benchmarks, the SWE-bench runs and their arms (#326); then Plan (parts/plan-page.js), which no key
  // of app.js's own opens.
  const TABS = [['terminal', 'Terminal'], ['overview', 'Overview'], ['belt3d', '3D View'], ['rules', 'Rules'], ['tests', 'Tests'], ['selfheals', 'Self-heals'], ['bench', 'Benchmarks'], ['plan', 'Plan']];
  const SIZES = ['small', 'wide', 'full'];
  const DENSITIES = ['comfortable', 'compact'];
  const THEMES = ['system', 'light', 'dark'];
  const CLOCKS = ['12-hour', '24-hour'];
  const DATES = ['mm/dd/yyyy', 'dd/mm/yyyy'];
  const PREFS0 = { density: 'comfortable', theme: 'system', time: '12-hour', date: 'mm/dd/yyyy' };
  const ROWS = 6;            // the default length of a panel that states none
  const ROW_SEL = '.rows > li';
  const ROW_PX = 8;          // a row that ends this far below a length drag's edge still counts as above it (lengthDrag)
  const REFRESH_MS = 15000;
  const ALIVE_MS = 45000;   // the collector's heartbeat is written every 15 s; three misses is a stopped collector
  const STALE_MS = 300000;  // a collection runs every 60 s (more while idle: alive.js idleSec, data.js idleCycleSec, status() in app-feed.js)
  // What every panel says when the page has had no data at all: what is not seen, and the one thing to try.
  // No data has loaded, so the page does not know of a build machine (remote()): it names none.
  const NOTHING = 'The page could not load the Board\'s data, so there is nothing to show yet. Press Restart the Board\'s feed, above.';
  const NO_ANSWER = 'the build machine did not answer. Make sure that it is on. Then try again';
  const MOTION_MS = 260;    // every animation this script runs stays under 300 ms
  const DEPENDS_MAX = 20;   // the issues one depends takes (mirrors DEPENDS_MAX in dashboard_server_base.py)
  const FOLD_MS = 140;      // a collapsing panel's body fades out (ct-panels.css .folding), then the panels below close up
  const SVG = 'http://www.w3.org/2000/svg';
  const ICONS = {  // ok, warn, bad and info: TONE_ICONS (app-shared.js), read when one is drawn (icon())
    grip: 'M9 6h.01M15 6h.01M9 12h.01M15 12h.01M9 18h.01M15 18h.01',
    up: 'M6 15l6-6 6 6', down: 'M6 9l6 6 6-6', right: 'M9 6l6 6-6 6',
    close: 'M6 6l12 12M18 6L6 18', sliders: 'M4 7h9M17 7h3M4 17h3M11 17h9M15 5v4M9 15v4',
    quiet: 'M8 12h8',
    expand: 'M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5', shrink: 'M9 4v5H4M15 4v5h5M9 20v-5H4M15 20v-5h5',
  };

  const doc = document;
  const modules = new Map();
  const panels = new Map();
  const RETRY_MS = 15000;   // a live feed the server refused is asked for again after this
  // visits: the tab changes since the page opened; a panel kept off the page while another tab showed reads it to
  // tell a return to its tab from a refresh (parts/tests-reset.js).
  let visits = 0;
  let layouts = {}, prefs = null, tab = 'overview', grid = null, loaded = false, failedLoads = 0, updatedAt = null, alive = null, aliveSeenAt = 0, aliveOld = false, aliveHeard = { at: null, seen: 0 }, view = null, dragging = null;
  let arranging = false, queued = false;
  // The live feed: the page server's WebSocket. While it is open each change comes as it happens, one panel at a
  // time, and data.js is not read; while it is not, data.js is read every REFRESH_MS as before.
  // At start a page with a feed does not read data.js: it draws from the feed's first snapshot. It reads data.js at
  // once only when the feed errors before anything is drawn (dataAsked: data.js was asked for already).
  // feedSeq counts the feed's snapshots, so a data.js asked for before one is not drawn over it.
  // last is what was drawn last ({updatedAt, panels}): the other tab's panels are drawn from it when that tab opens.
  let feed = null, feedOpen = false, last = null, feedSeq = 0, dataAsked = false;
  // The head line's tiles: head.js states them (DASH_APP.head); headView is what they are drawn in.
  let headMod = null, headView = null;
  // What app.js uses of its parts (parts/app-*.js), bound as each loads (core).
  let PAGE, address, answerer, applyLayout, arrangeSoon, behind, buildHead, cap, change, clip, clock, depPicked,
    depRef, details, draw, drawHead, dur, earlierTip, failure, failureLine, failureShort, findingText, findings, splitNotBuilt,
    fixNow, flip, follow, fresh, goTo, idsOf, inRow, issueLink, joined, judged, keep, keptGet, keptScope,
    lay, lengthDrag, lengthOk, list, loopEnd, machineWord, machineState, modelName, move, output, overlay, pageOf,
    panelFaults, panelHref, param, params, partOf, pickRepo, project, projectSort, readLayout, refresh, refusal,
    restart, restartHere, retryText, reviewChip, rowsAbove, save, say, setLength, setTab, shownAgain, since,
    skeleton, stateBlock, survived, tabFromAddress, anchored, tabOf, tag, testProgress, tick, tip, toggle, tokCount, tokenSum, took, tool, track,
    trackDetail, trackShell, filedOf, unread, verdictSaid, wantOf, watchMotion, watchPanel, watchView, when, widthsOf, wireTips;

  const now = () => Date.now();
  const byId = (id) => doc.getElementById(id);
  function h(tag, cls, text) {
    const el = doc.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }
  function icon(name) {
    const svg = doc.createElementNS(SVG, 'svg'), path = doc.createElementNS(SVG, 'path');
    svg.setAttribute('viewBox', '0 0 24 24'); svg.setAttribute('class', 'ico'); svg.setAttribute('aria-hidden', 'true'); svg.setAttribute('focusable', 'false');
    path.setAttribute('d', ICONS[name] || window.DASH_SHARED.TONE_ICONS[name] || ICONS.quiet);
    svg.append(path);
    return svg;
  }
  // A status is never colour alone: every chip carries its word and an icon of its own shape.
  function chip(word, tone) {
    const t = ['ok', 'warn', 'bad', 'info'].includes(tone) ? tone : 'quiet';
    const el = h('span', `chip chip-${t}`);
    el.append(icon(t), h('span', null, word));
    return el;
  }
  // Who opened an issue (the snapshot's by: {login, role, pastContributor}, openedby in lib/paths.sh) as one chip:
  // `You` (quiet), `@login · collaborator` (info) or `@login · outside` (bad, ` · past contributor` when it applies).
  // null when the snapshot does not say who opened it.
  function submitter(by) {
    if (!by || typeof by !== 'object' || !['you', 'collaborator', 'outside'].includes(by.role)) return null;
    if (by.role === 'you') return chip('You', 'quiet');
    const who = typeof by.login === 'string' && by.login ? `@${by.login}` : 'someone';
    return by.role === 'collaborator' ? chip(`${who} · collaborator`, 'info') : chip(`${who} · outside${by.pastContributor === true ? ' · past contributor' : ''}`, 'bad');
  }
  const motion = () => doc.documentElement.dataset.motion !== 'off';
  const parse = (iso) => { const t = typeof iso === 'string' ? Date.parse(iso) : NaN; return Number.isNaN(t) ? null : t; };
  const OLD_READING_MS = 15 * 60 * 1000;
  function oldReading(iso) {
    const t = parse(iso);
    return t !== null && now() - t > OLD_READING_MS;
  }
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  // The median of the numbers xs, or null with none (DASH_APP.median): the Benchmarks' figures (panels/bench.js) and
  // the run time of a test file in the Rules tab's Card Spine picker (parts/rules-spine.js).
  const median = (xs) => { const s = xs.slice().sort((a, b) => a - b); return s.length ? (s[(s.length - 1) >> 1] + s[s.length >> 1]) / 2 : null; };
  // A panel's link (panelHref) with each key of set (a key to its value, as goTo's set) put in its address before the
  // panel's #, its value encoded; a key whose value is missing or empty is left out (ctx.panelHref(id, set)). So a
  // link opened in a new tab opens what a plain click opens with goTo(id, set): the Rules links of the Needs you
  // panel (panels/needs.js), Rules › Self-heals (parts/heals-page.js) and ruleChip.
  const hrefWith = (href, set) => href.replace('#', `${Object.entries(set || {}).filter(([, v]) => v !== undefined && v !== null && v !== '').map(([k, v]) => `&${k}=${encodeURIComponent(v)}`).join('')}#`);
  // A warning chip of words in a link to the rule rule on the Rules tab (?view=rules&rule=<rule>), with the class cls
  // and the data-act act (DASH_APP.ruleChip): the Tests page head's nightly and Card Spine notices
  // (parts/tests-suite.js) and the Rules tab's Card Spine row (parts/rules-spine.js). Opened in a new tab, the link keeps
  // the project Show picked (?project=) and names repo, the project whose data drew the notice (?repo=, the project
  // steered with All projects shown), so it opens that project's rule, not another's or the project choice; a plain
  // click goes there in this tab. ctx: the panel's ctx.
  function ruleChip(ctx, words, rule, cls, act, repo) {
    const a = ctx.h('a', cls), only = ctx.param('project'), r = repo || only;
    a.href = ctx.panelHref('rules', { view: 'rules', rule, project: only, repo: r }); a.dataset.act = act;
    a.append(ctx.chip(words, 'warn'));
    a.addEventListener('click', (e) => {
      if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
      e.preventDefault(); ctx.goTo('rules', { view: 'rules', rule });
    });
    return a;
  }
  function ago(ms) {
    const s = Math.max(0, Math.floor(ms / 1000));
    if (s < 60) return 'under a minute';
    const m = Math.floor(s / 60), hr = Math.floor(m / 60), d = Math.floor(hr / 24);
    if (m < 60) return `${m} min`;
    if (hr < 24) return `${hr} h ${String(m % 60).padStart(2, '0')} min`;
    return `${d} d ${hr % 24} h`;
  }
  const detected = Intl.DateTimeFormat().resolvedOptions().timeZone;
  const zoneId = () => prefs?.timezone || detected;
  let cachedZone;
  function timezone(ms = Date.now()) {
    const id = zoneId(), minute = Math.floor(ms / 60000);
    if (cachedZone?.id === id && cachedZone.minute === minute) return cachedZone;
    const name = (timeZoneName) => new Intl.DateTimeFormat('en-US', { timeZone: id, timeZoneName })
      .formatToParts(ms).find((p) => p.type === 'timeZoneName').value;
    const offset = name('longOffset'), abbr = name('short');
    const minutes = offset === 'GMT' ? 0 : (offset[3] === '-' ? -1 : 1) * (Number(offset.slice(4, 6)) * 60 + Number(offset.slice(7)));
    cachedZone = { id, detected, minute, abbr, minutes, offset: offset.replace('GMT', 'UTC') };
    return cachedZone;
  }
  function parseTime(text) {
    const m = /^(\d{1,2}):([0-5]\d)(?:\s*(AM|PM))?$/i.exec(text.trim());
    if (!m || (m[3] ? +m[1] < 1 || +m[1] > 12 : +m[1] > 23)) return NaN;
    return (m[3] ? +m[1] % 12 + (m[3].toUpperCase() === 'PM' ? 12 : 0) : +m[1]) * 60 + +m[2];
  }
  // Daily schedules have no date. Apply the same current offset in both directions, even across midnight.
  function schedule() {
    const { minutes: shift, abbr, id } = timezone();
    const local = (value) => value.split('-').map((t) => stamp((parseTime(t) + shift) * 60000, { zone: 'UTC' })).join('-');
    const host = (value) => {
      const n = parseTime(value);
      return Number.isFinite(n) ? new Date((n - shift) * 60000).toISOString().slice(11, 16) : '';
    };
    const range = (value) => value.split('-').map(host).join('-');
    return { local, host, range, abbr, id, label: (value) => `${local(value)} ${abbr}` };
  }
  function batchTime(value, act, name, save) {
    const z = schedule(), box = h('span', 'rules-suite-field'), input = h('input', 'field');
    input.dataset.act = act;
    input.setAttribute('aria-label', `${name}: at a time in ${z.id}`);
    input.value = typeof value === 'string' ? z.local(value) : '';
    input.addEventListener('input', () => input.setCustomValidity(''));
    input.addEventListener('change', () => {
      const utc = z.host(input.value);
      if (utc) save(utc);
      else {
        input.setCustomValidity('Enter a time such as 15:30 or 3:30 PM.');
        input.reportValidity();
      }
    });
    box.append('At (', zoneLink(), ') ', input);
    return box;
  }
  function zoneLink(label = timezone().abbr) {
    const b = h('button', 'zone-link', label);
    b.type = 'button';
    b.title = timezone().id + ' · Change timezone in Account & Security';
    b.addEventListener('click', () => window.CT_ACCOUNT.open(b, 'me'));
    return b;
  }
  // The Board's clock and date in Preferences. Calendar-only values can specify UTC.
  const stampFormats = new Map();
  function stamp(ms, { date = false, time = true, seconds = false, zone, showZone = false } = {}) {
    // A page that has not read the layout yet reads the kept Time and Date.
    const p = prefs || prefsOf(stored()), h24 = p.time === '24-hour';
    zone ??= zoneId();
    const key = `${zone} ${h24} ${showZone}`;
    if (!stampFormats.has(key)) {
      stampFormats.set(key, new Intl.DateTimeFormat('en-US', { timeZone: zone, hourCycle: h24 ? 'h23' : 'h12',
        timeZoneName: showZone ? 'short' : undefined,
        year: 'numeric', month: '2-digit', day: '2-digit', hour: 'numeric', minute: '2-digit', second: '2-digit' }));
    }
    const v = Object.fromEntries(stampFormats.get(key).formatToParts(ms).map((x) => [x.type, x.value]));
    const day = p.date === 'dd/mm/yyyy' ? `${v.day}/${v.month}/${v.year}` : `${v.month}/${v.day}/${v.year}`;
    const hm = `${h24 ? v.hour.padStart(2, '0') : v.hour}:${v.minute}${seconds ? `:${v.second}` : ''}${h24 ? '' : ` ${v.dayPeriod}`}`;
    return [date && day, time && (showZone ? `${hm} ${v.timeZoneName}` : hm)].filter(Boolean).join(', ');
  }
  // Invert a full stamp. Check both sides of a clock change so a skipped or repeated hour cannot
  // silently select a different instant. Matching the stamp also rejects dates such as 31 February.
  function parseStamp(text) {
    const m = /^(\d\d)\/(\d\d)\/(\d{4}), (\d{1,2}:\d\d):([0-5]\d)( AM| PM)?$/i.exec(text);
    if (!m) return null;
    const minutes = parseTime(m[4] + (m[6] || ''));
    if (!Number.isFinite(minutes)) return null;
    const [day, month] = prefs.date === 'dd/mm/yyyy' ? [m[1], m[2]] : [m[2], m[1]];
    const local = Date.UTC(+m[3], +month - 1, +day, 0, minutes, +m[5]);
    const offsets = new Set([timezone(local - 86400000).minutes, timezone(local + 86400000).minutes]);
    const matches = [...offsets].map((offset) => local - offset * 60000)
      .filter((ms) => stamp(ms, { date: true, seconds: true }) === text.toUpperCase());
    return matches.length === 1 ? new Date(matches[0]).toISOString().replace('.000Z', 'Z') : null;
  }
  // est: the figure holds a step priced as an estimate (a step whose usage was read in part or not at all): it has `~`.
  function money(v, est) {
    if (typeof v !== 'number' || !Number.isFinite(v)) return 'not priced';
    return `${est ? '~' : ''}$${v.toFixed(2).replace(/\B(?=(\d{3})+(?!\d))/g, ',')}`;
  }
  // The Time and Date set in Customize, as one text.
  function form() { const p = prefs || prefsOf(stored()); return `${p.time} ${p.date} ${zoneId()}`; }
  // A number counts from the value this panel showed last to the new one.
  // done(), when given, runs once the figure shows its new value.
  function tween(el, from, to, fmt, done) {
    const raf = window.requestAnimationFrame, id = (el.tweenId = (el.tweenId || 0) + 1);
    if (!motion() || typeof raf !== 'function') { el.textContent = fmt(to); if (done) done(); return; }
    const t0 = now();
    el.textContent = fmt(from);
    const step = () => {
      if (el.tweenId !== id) return;
      const t = Math.min(1, (now() - t0) / MOTION_MS), e = 1 - (1 - t) * (1 - t);
      el.textContent = fmt(t === 1 ? to : from + (to - from) * e);
      if (t < 1) raf(step); else if (done) done();
    };
    raf(step);
  }
  // A figure that counts from the value shown last under its key (in nums) to the new one; a figure not known is said.
  // done(), when given, runs once a counting figure has reached its new value; one that counts is tweening (ctx.patch).
  // into, when given, updates that existing node in place instead of making a new span.
  function counter(nums, key, value, fmt, done, into) {
    const el = into || h('span', 'num'), prev = nums.get(key), f = fmt || String;
    nums.set(key, value);
    el.classList.toggle('unknown', typeof value !== 'number');
    if (typeof value !== 'number' || typeof prev !== 'number' || prev === value) {
      el.tweenId = (el.tweenId || 0) + 1;
      el.tweening = false;
      const text = f(value);
      if (el.textContent !== text) el.textContent = text;
    } else { el.tweening = true; tween(el, prev, value, f, done); }
    return el;
  }
  // kept: the box this list drew before (a panel that keeps its nodes through a refresh, panels/board.js), or null. A
  // box of the same list is kept, with its buttons, and its buttons act on these items; any other is drawn anew.
  // at: where the caller puts the box, 'after' the rows (the default) or 'before' them. A box before the rows starts
  // with "Showing <drawn> of <N>" ("Showing all <N>" with its buttons hidden once all are drawn), shows for a list of
  // more than `size` items only, and never scrolls the page after Show more: the focus stays on Show more, or, when
  // that press drew the last items and the button hid, goes to the count without a scroll (preventScroll).
  function more(key, items, show, size, done, scope = '', kept = null, at = 'after') {
    const before = at === 'before', step = size || PAGE, n = items.length;
    const again = !!kept && kept.dataset.list === key && typeof kept.go === 'function' && kept.hasAttribute('data-at') === before;
    const box = again ? kept : h('div', 'show-more'), btn = (act) => (again ? box.querySelector(`:scope > [data-act="${act}"]`) : h('button', 'btn btn-quiet'));
    const next = btn('list-more'), all = btn('list-all'), count = before ? (again ? box.querySelector(':scope > .show-more-count') : h('span', 'show-more-count')) : null;
    box.dataset.list = key;
    if (before) box.dataset.at = 'before';
    app.setAttr(box, 'data-items', String(n)); app.setAttr(box, 'data-step', String(step));
    const shown = () => { const want = pageOf(scope, key) || step; return want === 'all' ? n : Math.min(n, want); };
    const paint = (clicked) => {
      const limit = shown();
      show(items.slice(0, limit));
      // A page drawn again here, not by its panel's draw (Show more, Show all): its long texts as parts too.
      if (clicked && box.isConnected) app.textParts(box.closest('.panel-body') || box.parentElement);
      const off = before ? n <= step : limit >= n;
      if (box.hidden !== off) box.hidden = off;
      if (before) {
        [next, all].forEach((b) => { if (b.hidden !== limit >= n) b.hidden = limit >= n; });
        app.setText(count, limit >= n ? `Showing all ${n}` : `Showing ${limit} of ${n}`);
      }
      app.setText(next, `Show ${step} more`);
      app.setText(all, `Show all (${n})`);
    };
    // The buttons call the box's go, which each draw sets: a kept box's buttons show the items of its last draw.
    box.go = (kind) => {
      if (kind === 'all') { keep('pages', scope, key, 'all'); paint(true); if (done) done('all'); return; }
      const was = shown();
      keep('pages', scope, key, was + step); paint(true); if (done) done('more');
      // Before the rows, the focus stays on Show more; on the count when that page was the last and the button hid. The
      // count can be above the window (the reader scrolled down to the button's foot): the focus moves with no scroll.
      if (before) { if (next.hidden) { count.tabIndex = -1; DASH_FOCUS.focusQuiet(count); } return; }
      let row = rowsAbove(box)[was];
      for (let g = row && row.parentElement.closest('details:not([open])'); g; g = g.parentElement && g.parentElement.closest('details:not([open])')) {
        const head = g.querySelector(':scope > summary');
        if (head) row = head;
      }
      if (row) { if (row.matches('li, tr') && !row.hasAttribute('tabindex')) row.tabIndex = -1; DASH_FOCUS.focusInto(row); }
    };
    if (!again) {
      [[next, 'more'], [all, 'all']].forEach(([b, kind]) => { b.type = 'button'; b.dataset.act = `list-${kind}`; b.addEventListener('click', () => box.go(kind)); });
      if (before) box.append(count);
      box.append(next, all);
    }
    paint();
    return box;
  }

  // ---- what stops the loop, and dependencies: words the machine head, Projects and the Board share ----
  function stateLabel(state) {
    return state.replace(/^paused by quiet hours \(until ((?:[01]\d|2[0-3]):[0-5]\d) UTC\)$/,
      (_, end) => `paused by quiet hours (until ${schedule().label(end)})`);
  }
  // Belt and Projects can each load without the other panel.
  const MACHINE_LIMIT = 'paused by all-projects daily limit';
  const machineTone = (state) => state === 'running' ? 'ok' : ['stopped', 'control record unreadable'].includes(state) ? 'bad' : 'warn';
  function machineStateLabel(state) {
    if (state === 'control record unreadable') return 'Settings not read';
    if (state === MACHINE_LIMIT) return 'Paused by the all-projects daily limit';
    const label = stateLabel(state);
    return label.charAt(0).toUpperCase() + label.slice(1);
  }
  // One line for a loop that picks nothing: who paused it and how to start it again. name: the project, or null for the whole machine; guard: the weekly-limit guard's percent, or null; reason: why the
  // loop paused itself (a sign-in failure: health's reason, shown beside it), or null; day: {spent: the snapshot's cost.today, estimate: how many of today's steps it prices as an estimate, limit: the rule dayusd, reading: the weekly percent the guard holds against}, a figure not a number left out. Nothing for a loop that runs. The daily-limit guard (daywhy(), conveyor/lib/records.sh) counts no estimated step, while cost.today does: spent is named only when estimate is a known 0, so the line never shows a spend that is not the guard's.
  function pausedSaid(state, name, guard, reason, day = {}) {
    if (state === 'paused by daily limit') return `Paused: today's spend${num(day.spent) && day.estimate === 0 ? ` ${money(day.spent)}` : ''} reached 90% of the${num(day.limit) && day.limit > 0 ? ` ${money(day.limit)}` : ''} daily limit. Raise or turn off the limit on the Rules tab, or wait for midnight.`;
    const resume = name ? `Resume ${name}` : 'Resume all projects';
    if (state === 'paused' && reason) return `Paused by Conveyor for the reason shown. Fix it, then ${resume} to pick again.`;
    if (state === 'paused') return name ? `Paused by you (Pause ${name}). ${resume} to pick again.` : `Every project paused by you (Pause all projects). ${resume} to pick again.`;
    if (state === 'paused by guard') return `Paused by the weekly-limit guard${num(guard) ? ` at ${guard}%` : ''}${num(day.reading) ? `: the weekly reading is ${Math.round(day.reading * 10) / 10}%` : ''}. ${num(guard) ? `Picks resume when the weekly reading falls under ${guard}%, or when you set "Pause at the weekly Claude limit" in Rules above ${num(day.reading) ? `${Math.round(day.reading * 10) / 10}%` : 'the weekly reading'}, or turn it off.` : 'Raise or turn off "Pause at the weekly Claude limit" in Rules to pick again.'}`;
    if (state === 'stopped' && name) return `Stopped by Stop now: the cards in progress went back to the queue. ${resume} to pick again.`;
    if (typeof state === 'string' && state.startsWith('paused')) return `Paused${stateLabel(state).slice(6)}.`;
    return null;
  }

  // ---- a card's step track: Build, Review, Fix, Test, Land, Push ----
  // Each step is done (a check mark and the time it took), now (lit, its running time), to come (muted), skipped (a
  // dash) or failed (a cross, and why); never colour alone. The join before a step fills once the card has reached
  // it, so the track reads as one bar of progress from left to right, by steps, never by time.
  const STEP_NAMES = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
  const AT = { brief: 0, build: 0, lint: 0, review: 1, fix: 2, fit: 3, tests: 3, waiting: 4, landing: 4, push: 5, issue: 5 };
  const stepAt = step => Object.hasOwn(AT, step) ? AT[step] : undefined;
  const reviewed = c => (num(c?.review) && c.review >= 1) || (Array.isArray(c?.reviews) && c.reviews.length >= 1);
  // Step i's state without a track: keep a prior track's finished steps, set only `at`, and prove Review ran.
  function stepState(i, at, card, nowState = 'now', prev = null) {
    if (!(at >= 0)) return 'todo';
    if (i === at) return nowState;
    const p = prev?.[i]?.state;
    if (p === 'done' || p === 'skipped') return p;
    if (i > at) return 'todo';
    return i === 2 || (i === 1 && !reviewed(card)) ? 'todo' : 'done';
  }
  function currentFile(f) {
    const file = f?.now?.file;
    return typeof file === 'string' && file && num(f.run) && num(f.of)
      ? { file, number: Math.min(f.run + 1, f.of) } : null;
  }

  // ---- one guard rule for every button that changes real work ----
  // A change easily undone (hold, queue, move, pause, a rule) acts on one click, and the line that confirms it carries
  // Undo (undoLine). One that costs money or time ('spend': retry, queue all, queue anyway, a test run, a restart) and one
  // that cannot be undone ('final': close, stop now, dismiss, remove a user, its consequence in its words) act on a
  // second click: the first turns the button to `ask` for DASH_SHARED.ARM_MS, and it looks apart from a one-click button. No browser
  // dialog: it looks like nothing else on the page and blocks it.
  // A button with its own aria-label hears the ask too while armed: its label would hide the changed text. The armed
  // window's end is in data-arm-end; a caller that arms a new copy of a button armed before (a row drawn anew) sets it
  // first, so the copy keeps the window of the first click and does not start a new one. The label is b's nodes as drawn (text.fill's parts stay); ask is a text or nodes (a fragment text.fill drew).
  function twice(b, tier, ask, go) {
    const label = Array.from(b.childNodes, (n) => n.cloneNode(true)), named = b.getAttribute('aria-label'), words = typeof ask === 'string' ? ask : ask.textContent;
    let timer = null;
    b.classList.add(tier === 'final' ? 'btn-final' : 'btn-cost');
    b.dataset.guard = tier;
    const reset = () => {
      window.clearTimeout(timer); timer = null; b.replaceChildren(...label.map((n) => n.cloneNode(true))); b.setAttribute('aria-pressed', 'false'); delete b.dataset.armed; delete b.dataset.armEnd;
      if (named !== null) b.setAttribute('aria-label', named);
    };
    b.setAttribute('aria-pressed', 'false');
    // carry() (parts/app-parts.js) can move this listener onto a kept button o whose copy is b, so check
    // e.currentTarget.isConnected (the button on the page) rather than b.isConnected.
    b.addEventListener('click', (e) => {
      const phase = e.currentTarget.dataset?.afPhase;
      if (b.disabled || (phase && phase !== 'lost') || e.currentTarget.dataset?.afRetry || !e.currentTarget.isConnected) { if (!e.currentTarget.isConnected && timer !== null) reset(); return; }
      if (timer === null) {
        const now = Date.now(), armMs = window.DASH_SHARED.ARM_MS, set = Number(b.dataset.armEnd), end = set > now && set <= now + armMs ? set : now + armMs;
        if (typeof ask === 'string') b.textContent = ask; else b.replaceChildren(ask.cloneNode(true)); b.setAttribute('aria-pressed', 'true'); b.dataset.armed = ''; b.dataset.armEnd = String(end);
        if (named !== null) b.setAttribute('aria-label', words);
        timer = window.setTimeout(reset, end - now);
        return;
      }
      reset();
      go();
    });
    return b;
  }
  // What a one-click change says it did, with Undo when undo is given: it sends the opposite change once.
  function undoLine(text, undo) {
    const isNode = text && typeof text === 'object';
    const box = h('span', 'undo-line', isNode ? null : text);
    if (isNode) box.append(text);
    if (typeof undo === 'function') {
      const b = h('button', 'btn btn-quiet btn-undo', 'Undo');
      b.type = 'button'; b.dataset.act = 'undo';
      b.addEventListener('click', () => { b.disabled = true; undo(); });
      box.append(' ', b);
    }
    return box;
  }

  function goLogin(r) {
    if (r && (r.status === 401 || (r.redirected && /\/login$/.test(String(r.url || ''))))) window.location.assign('/login');
    return r;
  }
  // The page's only writes: an answer to a decision, a control action, the collector restart, Customize's Time and Open
  // at start, a plugin problem's Dismiss, preview and filing, and the Release panel's Save of notes, all to its own host.
  function post(path, body) {
    const options = { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) };
    if (path === 'control' || path === '/control') return postControl(path, options, body.action);
    if (path === 'machine' || path === '/machine') return postControl(path, options, 'machine');
    return window.fetch(path, options).then(goLogin);
  }
  async function postControl(path, options, action) {
    const limits = window.DASH_LIMITS, seconds = limits?.[action] ?? limits?.default;
    const failed = (message) => Object.assign(new Error(message), { localError: message });
    if (!Number.isFinite(seconds) || seconds <= 0) throw failed('Cannot read the Board time limit. Reload the page.');
    const request = new window.AbortController();
    let timer;
    const deadline = new Promise((_, reject) => {
      timer = window.setTimeout(() => {
        reject(failed('No answer from the Board. The change may not have been made. Look at the value again before you repeat it.'));
        request.abort();
      }, (seconds + 10) * 1000);
    });
    try {
      const answer = window.fetch(path, { ...options, signal: request.signal }).then(goLogin);
      const r = await Promise.race([answer, deadline]);
      // Keep the deadline through the last byte. A lost body cannot take back the status.
      if (r.body) {
        try {
          const text = await Promise.race([r.text(), deadline]);
          r.text = async () => text;
        } catch (error) {
          r.text = () => Promise.reject(error);
        }
      }
      return r;
    } finally {
      window.clearTimeout(timer);
    }
  }
  // For actions whose status is enough. Callers that need the body read r.text() directly.
  function textOrStatus(r) {
    return r.text().catch(() => `the build machine answered ${r.status}, but the reply text was lost`);
  }
  function stored() {
    let s;
    try { s = JSON.parse(window.localStorage.getItem(STORE_KEY)); } catch { s = null; }
    return s && typeof s === 'object' ? s : {};
  }
  const prefsOf = (s) => {
    const out = { density: DENSITIES.includes(s.density) ? s.density : PREFS0.density, theme: THEMES.includes(s.theme) ? s.theme : PREFS0.theme,
      time: CLOCKS.includes(s.time) ? s.time : PREFS0.time, date: DATES.includes(s.date) ? s.date : PREFS0.date };
    // pulse.html loads app.js without parts/ct-notify-rules.js and calls prefsOf() via stamp().
    if (window.CT_NOTIFY_RULES) out.notify = window.CT_NOTIFY_RULES.normalizePrefs(s.notify);
    out.timezone = s.timezone ?? '';
    return out;
  };
  // By keyboard: up a row shorter, down a row longer (to all at the last), Page Up and Down five, Home one, End all.
  function lengthKey(p, e) {
    const n = Number(p.el.dataset.rows) || 0, want = wantOf(p), cur = want === 'all' ? n : Math.min(n, want);
    const to = { ArrowUp: cur - 1, ArrowLeft: cur - 1, ArrowDown: cur + 1, ArrowRight: cur + 1, PageUp: cur - 5, PageDown: cur + 5, Home: 1, End: n }[e.key];
    if (to === undefined || !n) return;
    e.preventDefault();
    const v = to >= n ? 'all' : Math.max(1, to);
    setLength(p, v, `${p.mod.title} shows ${v === 'all' ? `all ${n}` : `${v} of ${n}`} rows`);
    DASH_FOCUS.focusQuiet(p.grip);
  }
  // Called each time the counts can change (each snapshot, a project picked, a layout applied). The page has no tab
  // bar: parts/ct-shell.js wraps this name and draws its destinations and their badges then.
  function drawTabs() {}

  // ---- words a phone can open ----
  // A phone shows no hover text. An item that explains itself only there (a step of a card's track, a fix's reason, a
  // line cut to fit, a figure's mark) carries its words in data-tip as well as its title: a tap on it opens them in a
  // small popover under it, and a second tap, a tap elsewhere or Escape closes it. A tap on such an item inside a link
  // opens its words, not the link. An item drawn again in its place closes its popover (tick()); an item kept in its
  // place and given new words shows them in its open popover, and one left with none (empty text) closes it (tip()).
  // The popover itself is drawn in parts/app-tabs.js.
  let tipAt = null;  // the item whose words are open
  // ---- one panel's frame (its tools, skeleton and states: parts/app-tabs.js) ----
  function frameHead(mod, el) {
    const id = mod.id, title = mod.title, head = h('header', 'panel-head');
    // Not a <button>: Firefox does not start a drag from one. It takes the focus and the arrow keys all the same.
    const drag = h('span', 'tool drag');
    drag.setAttribute('role', 'button'); drag.tabIndex = 0; drag.setAttribute('draggable', 'true');
    drag.setAttribute('aria-label', `Move ${title}: drag it, or press an arrow key`); drag.title = `Move ${title}: drag it, or press an arrow key`;
    drag.append(icon('grip'));
    drag.addEventListener('keydown', (e) => {
      const by = { ArrowUp: -1, ArrowLeft: -1, ArrowDown: 1, ArrowRight: 1 }[e.key];
      if (!by) return;
      e.preventDefault(); move(id, by); DASH_FOCUS.focusInto(drag);
    });
    drag.addEventListener('dragstart', (e) => {
      dragging = id; el.classList.add('dragging');
      if (e.dataTransfer) { e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', id); if (e.dataTransfer.setDragImage) e.dataTransfer.setDragImage(el, 16, 16); }
    });
    drag.addEventListener('dragend', () => { el.classList.remove('dragging'); if (dragging) { dragging = null; save(); say(`${title} moved`); } });
    const heading = h('h2', 'panel-title', title);
    heading.id = `panel-${id}-title`;
    const count = h('span', 'panel-count');
    count.id = `panel-${id}-count`;
    const tools = {
      up: tool('move move-up', `Move ${title} up`, 'up', () => { move(id, -1); DASH_FOCUS.focusInto(tools.up.disabled ? tools.down : tools.up); }),
      down: tool('move move-down', `Move ${title} down`, 'down', () => { move(id, 1); DASH_FOCUS.focusInto(tools.down.disabled ? tools.up : tools.down); }),
      collapse: tool('collapse', '', 'down', () => toggle('collapsed', id, !lay().collapsed.includes(id))),
      // The panel's width, among the widths it can take; applyLayout() shows the one in the layout.
      size: h('select', 'tool size'),
    };
    tools.size.id = `size-${id}`; tools.size.setAttribute('aria-label', `Width of ${title}`); tools.size.title = `Width of ${title}`;
    widthsOf(id).forEach((s) => { const o = h('option', null, s[0].toUpperCase() + s.slice(1)); o.value = s; tools.size.append(o); });
    tools.size.addEventListener('change', () => { const to = tools.size.value; change(() => { lay().sizes[id] = to; }, `${title} is now ${to}`); });
    // No hide (×) button on the panel head: it read as "close", and one stray tap on a phone took the panel off the page.
    const bar = h('div', 'panel-tools');
    bar.append(tools.size, tools.up, tools.down, tools.collapse);
    // A panel's own actions on its whole list (ctx.headActs), between its count and the panel's tools.
    const acts = h('span', 'panel-acts');
    acts.hidden = true;
    head.append(drag, heading, count, acts, bar);
    return { head, heading, count, tools, acts };
  }
  function frameDrag(el, id) {
    // While a panel is dragged, the one under the pointer makes room at once; the order is saved on drop.
    el.addEventListener('dragover', (e) => {
      if (!dragging || dragging === id) return;
      e.preventDefault();
      // Past the middle of the panel under the pointer: down a panel that fills its row, across one that shares it.
      const r = el.getBoundingClientRect(), l = lay();
      const after = r.width > grid.clientWidth * 0.6 ? e.clientY > r.top + r.height / 2 : e.clientX > r.left + r.width / 2;
      const rest = l.order.filter((x) => x !== dragging), at = rest.indexOf(id) + (after ? 1 : 0);
      rest.splice(at, 0, dragging);
      if (rest.join() !== l.order.join()) flip(() => { l.order = rest; applyLayout(); });
    });
    el.addEventListener('drop', (e) => e.preventDefault());
  }
  function frameCtxActions(p, heading, acts) {
    const mod = p.mod, title = mod.title;
    return {
      // number(key, value, format, into): a figure that counts from the value this panel showed under that key last time.
      number: (key, value, fmt, into) => counter(p.nums, key, value, fmt, undefined, into),
      // headActs(...nodes): the panel's actions on its whole list, drawn in its heading; with none, the heading has none.
      // None, on a heading with none, writes nothing (a collapsed or data-ct-off panel takes them out at each part: app-feed.js, defer).
      headActs(...nodes) { if (!nodes.length && !acts.firstChild && acts.hidden) return; acts.replaceChildren(...nodes); acts.hidden = !nodes.length; },
      // title(text): the panel's heading says text ("Board: sample", a panel that shows one project), or its title again.
      title(text) { app.setText(heading, text || mod.title); },
      // count(n): the panel's header count (null: none), for a local redraw that changes it (app-feed.js, putCount).
      count(n) { app.putCount(p, n); },
      // relength(): the panel's rows changed without a new part (a group opened, a draw of its own): its help lines are put at
      // their places again (helpLines, parts/app-feed.js), and its length is worked out again. arranged(fn): fn runs once after the next arrange() has cut each panel to its length (app-layout.js).
      relength() { app.helpLines(p, p.state); clip(p); arrangeSoon(); }, arranged: (fn) => app.arranged(fn),
      // expand(id): panel id opened when it is collapsed, for a control that jumps into it (the presets' panels).
      expand: (id) => app.expand(id),
      // redraw(): the panel drawn again from the part it has, its count too (what the owner did changed what it shows).
      redraw() { app.hold(`redraw:${mod.id}`, () => { p.drawn = undefined; if (last) draw(p, last.panels[partOf(mod.id)]); arrangeSoon(); }); },
      // later(): true when this panel is collapsed or hidden by a shell view (data-ct-off), so a panel file's draw of
      // all its panels (Board, Rules, Tests) leaves it out; it is drawn when it opens or shows again (app-feed.js, later).
      later: () => app.later(p),
      // more(key, items, show, size, kept, at): the shared long list (see more above, with kept and at), kept per panel and key. Its
      // step is the panel's length (mod.rows) unless size says another; the list is then the panel's one length control
      // (clipPlan). The Show all of a list of the panel's rows shows all of the panel too: a length the owner set (its
      // edge) goes back to the default, all. That of a list inside a row (a project's changes in Release) shows that list only.
      more: (key, items, show, size, kept, at) => {
        const box = more(`${mod.id}:${key}`, items, show, size || (mod.rows === 'all' ? PAGE : mod.rows), (kind) => {
          if (kind === 'all' && !inRow(p, box) && layouts[tabOf(mod.id)].lengths[mod.id] !== undefined) setLength(p, 'all', `${title} shows all its rows`);
          else { clip(p); arrangeSoon(); }
        }, keptScope(mod), kept, at);
        return box;
      },
      // kept(kind, name) and keep(kind, name, value): what a reload keeps (see keep above). Kind 'draft' is one for
      // every project (its name names the record); any other kind is kept by the project the panel shows (keptScope).
      kept: (kind, name) => keptGet(kind, kind === 'draft' ? '' : keptScope(mod), name),
      keep: (kind, name, value) => keep(kind, kind === 'draft' ? '' : keptScope(mod), name, value),
      // holdReload(key, on): while on, the page does not load a new version by itself (parts/app-view.js newView).
      holdReload: (key, on) => app.holdReload(key, on),
    };
  }
  function frameCtx(p, heading, acts) {
    const mod = p.mod;
    return Object.assign({
      h, chip, levelChip: app.levelChip, submitter, icon, tip, unread, md: (...a) => app.md(...a), metaPills: app.metaPills,
      // Call before a panel draws a part again; the function it returns puts the keyboard back on a name drawn anew
      // (no scroll). Focus opens a lint command's tip, so a tip the reader had closed (Escape) is shut again.
      focusKeeper: () => {
        const open = !!app.tipAt && app.tipAt === doc.activeElement;
        return (el) => { DASH_FOCUS.focusQuiet(el); if (!open) app.closeTip(); };
      },
      // The Board's two ways to focus (focus.js): focusQuiet for a draw, focusInto for a move the user asked for.
      focusQuiet: DASH_FOCUS.focusQuiet, focusInto: DASH_FOCUS.focusInto, say,
      get retry() { return retryText(); }, restartButton: (scope) => restartHere(scope ? `${mod.id}:${scope}` : mod.id), faults: panelFaults, get machine() { return machineWord(); }, machineState: () => machineState(), get answerer() { return answerer(); }, details, since, parse, clock, when, stamp, dur, took, tokCount, tokenSum, cap, money, modelName, findings, survived, loopEnd, judged, reviewChip, verdictSaid, output, issueLink, depRef, list, post, fresh, motion, state: stateBlock, track, drawTrack: app.drawTrack, trackDetail, trackShell, filedOf, earlierTip, testProgress, fixNow,
      param, params, pickRepo, project, askRules: app.askRules, askProject: (r, then) => app.askProject(r, then), now, tag, behind, setTab, restart, goTo, panelHref: (id, set) => hrefWith(panelHref(id), set), failure, failureLine, failureShort, splitNotBuilt, twice, undoLine, text: findingText, rawButton: app.rawButton,
      pausedSaid, refusal, depPicked, setText: (...a) => app.setText(...a), marked: (...a) => app.marked(...a), renew: (...a) => app.renew(...a), patch: (...a) => app.patch(...a), patchRow: (...a) => app.patchRow(...a), carry: (...a) => app.carry(...a), setAttr: (...a) => app.setAttr(...a), setHidden: (...a) => app.setHidden(...a), toggle: (...a) => app.toggleClass(...a), copyActs: (...a) => app.copyActs(...a), textRows: (...a) => app.textRows(...a), textParts: (...a) => app.textParts(...a),
      // Whether the lists are sorted by project (the machine head's sort): a panel that orders a list itself keeps each
      // project's rows together then.
      sorted: projectSort,
      // only(): the project Show picks (?project=), or null when it picks none or one the host no longer has.
      only: () => app.projectOnly(),
      // repos(): the host's projects in its order (machine.repos).
      repos: () => app.repoNames(),
      // picking(): true while this panel shows the project choice, not its data (Show at every project, a panel that
      // holds one project): a panel's own draw (a timer, a reply that came back) draws nothing then.
      picking: () => app.needsPick(mod),
      // steering(): true when the project chip opens a choice for this view (parts/ct-shell.js).
      steering: () => Boolean(app.steering && app.steering()),
      steer: (repo) => { if (app.steer) app.steer(repo); },
      // terminalsOn(): true when /api/terms reports terminals are enabled (parts/ct-shell.js).
      terminalsOn: () => Boolean(app.terminalsOn && app.terminalsOn()),
      // whole: whether this draw is to draw the panel whole (a new time format, project or model name), not only what
      // changed in its part: a panel that keeps its rows as they were draws each again then. rev(): the live feed's rev
      // of the part drawn now (equal revs: equal parts), or null for a part with none (data.js). unfiltered(): the data of that part before Show's filter (shownData), or null.
      get whole() { return p.whole === true; }, unfiltered: () => (p.part && p.part.data && typeof p.part.data === 'object' ? p.part.data : null), rev: () => (typeof p.rev === 'string' ? p.rev : null),
      // hours(): the Time set in Customize, 12-hour or 24-hour. updatedAt(): when the collector began the snapshot drawn
      // now (ms by the page host's clock), or null.
      hours: () => (prefs || prefsOf(stored())).time, updatedAt: () => updatedAt,
      // Whether this page has the live feed open, when what it shows was published (ms, or null), and when the host was
      // last heard from by the Board's live feed (alive.js's stream.heardAt, an ISO time, or null while no feed writes),
      // plus the newest heartbeat this page saw while alive.js had one (lastHeardAt, lastHeardSeen) so Health keeps it
      // even if alive.js dropped it before Health opened.
      feed: () => ({ open: feedOpen, updatedAt, stream: last?.panels?.health?.data?.stream, alive: alive?.stream,
        heardAt: alive && alive.stream && typeof alive.stream.heardAt === 'string' ? alive.stream.heardAt : null,
        lastHeardAt: aliveHeard.at, lastHeardSeen: aliveHeard.seen }),
    }, frameCtxActions(p, heading, acts));
  }
  function frame(mod) {
    const id = mod.id, title = mod.title, el = h('section', 'panel');
    el.id = `panel-${id}`; el.dataset.panel = id; el.dataset.state = 'loading'; el.dataset.tab = mod.tab;
    el.setAttribute('aria-labelledby', `panel-${id}-title`);
    const { head, heading, count, tools, acts } = frameHead(mod, el);
    const body = h('div', 'panel-body');
    body.id = `panel-${id}-body`;
    tools.collapse.setAttribute('aria-controls', body.id);
    body.append(skeleton());
    // The length: how many rows there are in all and the one control to show all, then the handle on the lower edge.
    const foot = h('div', 'panel-foot'), rowsNote = h('span', 'panel-rows'), showAll = h('button', 'btn btn-quiet show-all');
    rowsNote.setAttribute('aria-live', 'polite');
    showAll.type = 'button';
    foot.append(rowsNote, showAll);
    foot.hidden = true;
    const grip = h('div', 'panel-length');
    grip.setAttribute('role', 'slider'); grip.tabIndex = 0; grip.setAttribute('aria-orientation', 'vertical');
    grip.setAttribute('aria-label', `Length of ${title}: drag the edge, or press the up and down arrow keys`);
    grip.title = `Length of ${title}: drag, or the up and down arrow keys`;
    grip.hidden = true;
    el.append(head, body, foot, grip);
    frameDrag(el, id);
    const p = { mod, el, body, heading, count, tools, foot, rowsNote, showAll, grip, drawn: undefined, pick: '', state: 'loading', renders: 0, draws: 0, nums: new Map() };
    showAll.addEventListener('click', () => {
      // Show fewer of a panel whose lists were shown whole (clipApply): each list of its rows back to its first page,
      // the focus on the list's Show more.
      if (showAll.dataset.lists) {
        Array.from(body.querySelectorAll('.show-more[data-list]')).filter((b) => !inRow(p, b)).forEach((b) => keep('pages', keptScope(mod), b.dataset.list, undefined));
        p.ctx.redraw();
        const next = body.querySelector('.show-more:not([hidden]) [data-act="list-more"]');
        if (next) DASH_FOCUS.focusInto(next); else DASH_FOCUS.focusQuiet(showAll);
        return;
      }
      const all = showAll.textContent === 'Show all';
      setLength(p, all ? 'all' : mod.rows, all ? `${title} shows all its rows` : `${title} shows its first ${mod.rows} rows`);
      DASH_FOCUS.focusQuiet(showAll);
    });
    grip.addEventListener('keydown', (e) => lengthKey(p, e));
    grip.addEventListener('pointerdown', (e) => lengthDrag(p, e));
    watchPanel(p, head);
    p.ctx = frameCtx(p, heading, acts);
    return p;
  }
  // Customize's sheet, opened and closed here; what it lists is drawn by drawCustomize() (parts/app-feed.js).
  function wireCustomize() {
    const open = byId('customize-open'), sheet = byId('customize');
    const show = (on) => { sheet.hidden = !on; open.setAttribute('aria-expanded', String(on)); };
    open.addEventListener('click', () => show(sheet.hidden));
    byId('customize-close').addEventListener('click', () => { show(false); DASH_FOCUS.focusInto(open); });
    doc.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !sheet.hidden) { show(false); DASH_FOCUS.focusInto(open); } });
  }
  // The page's keys, one handler: 1 to 5 open the first five tabs in order, n goes to Needs you, / to the Board filter
  // and ? shows the list of keys (#keys; Esc or Close hides it and gives the focus back to where it was). A key typed in
  // a field, or with Ctrl, Alt or Meta (a browser's own keys), is left alone.
  function wireKeys() {
    const sheet = byId('keys'), close = byId('keys-close');
    if (!sheet) return;
    let back = null;
    const show = (on) => {
      if (on) back = doc.activeElement;
      sheet.hidden = !on;
      if (on) DASH_FOCUS.focusInto(close);
      else if (back && back.isConnected && back !== doc.body) DASH_FOCUS.focusInto(back);
    };
    close.addEventListener('click', () => show(false));
    doc.addEventListener('keydown', (e) => {
      if (doc.querySelector('dialog[open]')) return;
      if (e.key === 'Escape') { if (!sheet.hidden) show(false); return; }
      if (e.ctrlKey || e.altKey || e.metaKey || e.defaultPrevented) return;
      const t = e.target;
      if (t && t.closest && t.closest('input, textarea, select, [contenteditable]:not([contenteditable="false"])')) return;
      const n = '123456'.indexOf(e.key);
      if (e.key.length === 1 && n >= 0) setTab(TABS[n][0], true);
      else if (e.key === 'n') goTo('needs');
      else if (e.key === '/') {
        const proposals = tab === 'selfheals' && doc.querySelector('.sh-pane-audits:not([hidden]) .sh-pane-patterns:not([hidden]) [aria-keyshortcuts="/"]');
        if (proposals) {
          e.preventDefault();
          DASH_FOCUS.focusInto(proposals);
          return;
        }
        goTo('board');  // a collapsed Board is opened, as its filter is in the body the collapse hides
        const f = panels.has('board') && panels.get('board').el.querySelector('[data-filter="text"]');
        DASH_FOCUS.focusInto(f);
      } else if (e.key === '?') show(sheet.hidden);
      else return;
      e.preventDefault();
    });
  }
  // head.js: {label, tiles: [{key, label, panel, tone, drop, read(part, ctx)}], machine: {part, draw(el, data, ctx)}: the machine head}.
  function head(mod) {
    if (!mod || !Array.isArray(mod.tiles) || !mod.tiles.every((t) => t && typeof t.key === 'string' && typeof t.label === 'string' && typeof t.panel === 'string' && typeof t.read === 'function')) {
      throw new Error('a head tile needs key, label, panel and read');
    }
    headMod = mod;
  }
  // Each request the page sends, from the send until its answer's body is read: a reload in between loses the answer.
  // Panels and the Account page call window.fetch themselves, so it is window.fetch that counts them.
  // uncounted: the fetch not counted, for a read the page does again as it loads (a reload loses nothing of it).
  const asks = new Set();
  const uncounted = typeof window.fetch === 'function' ? window.fetch.bind(window) : window.fetch;
  if (typeof window.fetch === 'function') {
    const fetch0 = window.fetch;
    window.fetch = function (...args) {
      const ask = { answered: false, reading: 0 };
      asks.add(ask);
      return fetch0.apply(this, args).then((r) => { answered(ask, r); return r; }, (e) => { asks.delete(ask); throw e; });
    };
  }
  function answered(ask, r) {
    ask.answered = true;
    if (!r || typeof r !== 'object') return;
    ['json', 'text', 'blob', 'arrayBuffer', 'formData'].forEach((m) => {
      const read = r[m];
      if (typeof read !== 'function') return;
      r[m] = (...a) => {
        ask.reading += 1;
        const p = read.apply(r, a), end = () => { ask.reading -= 1; };
        Promise.resolve(p).then(end, end);
        return p;
      };
    });
  }

  // A panel module: {id, title, size (small, wide or full), tab (a tab of TABS: the one tab it is drawn on), rows
  // (its default length: how many rows it shows, or 'all'), rowSelector (what one of its rows is; default '.rows > li'),
  // rowsOnly (true: with none of its rows it has no rows, and is not measured by the blocks of its body: rowsOf()),
  // render, empty, error, isEmpty, and optionally count, tick, away() (called while the layout or shell leaves it out
  // of view: another tab's, hidden, collapsed or data-ct-off; applyLayout and ct-shell.js),
  // expanded() (called after applyLayout unhides a collapsed panel's body, even without a render), same and attention(data)
  // (how many things on it need the owner: the count on its tab), and folded(data, ctx, body) (called in place of render
  // while it is collapsed or hidden by data-ct-off: defer() in parts/app-feed.js; it draws nothing in its body, but may
  // keep state on it for tick or shared views, as Declined and Board do), and projects (true: it lists rows of every project, each naming its repo, so
  // the machine head's filter and sort apply to its part: shownData; 'each': it lists a row of each project itself,
  // which no filter cuts; with neither, it holds one project at a time: holdsOne), and declinedOf (the address parameter that cuts
  // it to the declined findings of one card: a review's declined count opens it there, judged()), and phoneFolded
  // (true: a report panel that starts collapsed to its heading on a phone, until the owner opens it: defaults()), and
  // closed (true: it starts collapsed to its heading at every width: defaults()), and anchor (an address ending #<anchor> opens
  // it at start: anchored()), and order (its place in its tab's default order, a number; a panel with none follows those with one, in the list's order: start(); one below 0, added since a layout was kept, goes first in it: tidy()), and
  // older(live, history) (its live part with the older entries of the history laid in: withOlder())}, and part (the id
  // of the panel on the list whose part it is drawn from: one file's part shown as more than one panel, such as the
  // Rules tab's; default its own id), and widths (the sizes it can take, its size among them; default every size:
  // the head's width control offers only these, and a kept layout's other width is read as its default: tidy()), and
  // help (its help lines, each [selector, 'afterend' or 'beforeend', text]: '.panel-head' is its head, any other
  // selector the first match in its body; drawn only while it shows its data: helpLines() in parts/app-feed.js).
  function panel(mod) {
    const need = ['render', 'empty', 'error', 'isEmpty'];
    if (!mod || typeof mod.id !== 'string' || typeof mod.title !== 'string' || !need.every((k) => typeof mod[k] === 'function')) throw new Error('a panel needs id, title, render, empty, error and isEmpty');
    const helpOk = (x) => Array.isArray(x) && x.length === 3 && typeof x[0] === 'string' && x[0] !== '' && ['afterend', 'beforeend'].includes(x[1]) && typeof x[2] === 'string' && x[2] !== '';
    if (mod.help !== undefined && !(Array.isArray(mod.help) && mod.help.every(helpOk))) throw new Error(`panel ${mod.id}: help is a list of [selector, 'afterend' or 'beforeend', text]`);
    // reads: the other parts the panel shows a fact of (the Rules panel's Card Spine row, of the Tests part): a change
    // of one draws the panel again, as its own part does, and its tab asks for them too (readsOf, parts/app-layout.js).
    if (mod.reads !== undefined && !(Array.isArray(mod.reads) && mod.reads.every((x) => typeof x === 'string' && x !== ''))) throw new Error(`panel ${mod.id}: reads is a list of part names`);
    modules.set(mod.id, Object.assign({}, mod, {
      part: typeof mod.part === 'string' && mod.part ? mod.part : mod.id,
      size: SIZES.includes(mod.size) ? mod.size : 'small',
      tab: TABS.some((x) => x[0] === mod.tab) ? mod.tab : 'overview',
      rows: lengthOk(mod.rows) ? mod.rows : ROWS,
      statedRows: lengthOk(mod.rows),
      widths: Array.isArray(mod.widths) && SIZES.includes(mod.size) && mod.widths.includes(mod.size) ? SIZES.filter((s) => mod.widths.includes(s)) : SIZES,
    }));
  }
  // A list entry whose file did not load, or did not register, still gets its place and says what is wrong.
  function missing(id) {
    // What to try in the text; the file that did not load on tap.
    const block = (el) => {
      el.replaceChildren(stateBlock('error', 'This panel is missing', 'Its code did not load. Reload the page to load it again.'));
      tip(el.querySelector('.state-detail'), details(`panels/${id}.js did not load.`));
    };
    return { id, title: id, size: 'small', tab: 'overview', rows: 'all', statedRows: true, isEmpty: () => false, render: block, empty: block, error: block };
  }
  // A 24-hour Time this browser kept before the Board sent any is sent once. It is not sent on each visit: the kept
  // Time is also the default that any other change saves, and would undo a Time set later in another browser. It is
  // kept only when the server keeps no Time yet (first: the server checks as it writes, set_time() in
  // dashboard_server_pages.py): one it keeps was set since, maybe in another browser, and stands (409). Either answer
  // marks this browser's Time sent; a send that fails is tried again on the next visit. A Time change made here whose
  // send failed (TIME_SENT_KEY 'change': parts/app-layout.js sendTime) is sent again as a change, whatever its value:
  // the server keeps it over the Time it holds.
  function sendKeptTime() {
    let sent;
    try { sent = window.localStorage.getItem(TIME_SENT_KEY); } catch { sent = null; }
    if (sent === 'change') { app.sendTime(); return; }
    if (sent || prefs.time === PREFS0.time) return;
    // A Time change made here while this send is out marks 'change' (sendTime): this answer then leaves it not sent.
    post('time', { time: prefs.time, first: true }).then((r) => {
      if (!r || !(r.ok || r.status === 409)) return;
      try { if (window.localStorage.getItem(TIME_SENT_KEY) === null) window.localStorage.setItem(TIME_SENT_KEY, '1'); } catch { /* then it is sent again next visit */ }
    }).catch(() => {});
  }
  // A watch of the window's size for one resize listener (DASH_APP.heightOnlyWatch, for the page's parts too): true when
  // this resize changed the height alone (a phone's address bar shown or hidden as the reader scrolls, issue 1929).
  function heightOnlyWatch() {
    let w = window.innerWidth, h = window.innerHeight;
    return () => { const only = window.innerWidth === w && window.innerHeight !== h; w = window.innerWidth; h = window.innerHeight; return only; };
  }
  // A resize that changed the window's height alone changes nothing the page lays out by: it is left alone, so it does
  // not move the page mid-scroll.
  function watchResize() {
    const heightOnly = heightOnlyWatch();
    window.addEventListener('resize', () => {
      if (heightOnly()) return;
      app.refit(true); arrangeSoon();
    });
  }
  function start() {
    if (!byId('grid')) return;  // the panels' place (index.html's #grid): a page without one has nothing to draw
    watchMotion();
    grid = byId('grid');
    (Array.isArray(window.DASH_PANELS) ? window.DASH_PANELS : []).forEach((id) => { if (!modules.has(id)) modules.set(id, missing(id)); });
    // The list decides the default order, whatever order the files loaded in. The panels drawn from one listed part
    // take its place on the list, in the order its file registered them; one drawn from a part not on the list is not shown.
    const ordered = (window.DASH_PANELS || []).flatMap((part) => Array.from(modules).filter(([id]) => partOf(id) === part));
    modules.clear();
    // A panel that states its order takes that place on its tab: the Overview mixes the panels of three parts.
    const rank = ([, mod]) => (Number.isFinite(mod.order) ? mod.order : Number.MAX_SAFE_INTEGER);
    ordered.sort((a, b) => rank(a) - rank(b)).forEach(([id, mod]) => modules.set(id, mod));
    readLayout();
    sendKeptTime();
    let kept = null;
    try { kept = window.localStorage.getItem(TAB_KEY); } catch { kept = null; }
    tab = anchored() || tabFromAddress() || (TABS.some((x) => x[0] === kept) ? kept : 'overview');
    address(tab, false);
    grid.replaceChildren();
    grid.classList.add('fresh');
    modules.forEach((mod, id) => panels.set(id, frame(mod)));
    wireCustomize();
    wireTips();
    wireKeys();
    applyLayout();
    buildHead();
    // Back and Forward may bring another project, filter or sort with the tab: every panel is drawn again from the data
    // it has, as a pick does. A #<anchor> expands its panel as at start, if ?tab= names no tab or its tab (anchored()).
    window.addEventListener('popstate', () => {
      const at = tabFromAddress(), a = anchored(at), t = at || a, was = tab;
      panels.forEach((p) => { p.drawn = undefined; });
      window.DASH_APP.showChanged?.(app.param('project'));  // Needs you ends a walk-through of another project, as setProject() does
      if (t) setTab(t, false);
      app.refollow();  // resubscribe the live feed to the project of the address now in view (healthy or reconnecting)
      app.askParts();  // the parts of the project the address names now (?repo=), as a steer asks for them
      if (tab === was) { if (a) applyLayout(); if (last) { idsOf(tab).forEach((id) => draw(panels.get(id), last.panels[partOf(id)])); arrangeSoon(); } }
      drawHead();
    });
    watchResize();
    // A restart costs the collector's time: it asks for a second click.
    const rs = byId('restart');
    rs.dataset.focus = 'head-restart';
    twice(rs, 'spend', 'Click again to restart the Board\'s feed', () => restart({ btn: rs, focus: 'head-restart', page: 'Alerts' }));
    tick();
    window.setInterval(tick, 1000);
    doc.addEventListener('visibilitychange', shownAgain);
    watchView();
    refresh(follow());
    window.setInterval(() => refresh(), REFRESH_MS);
  }

  // The parts of app.js, in the order boot.js loads them, before the panel files. Each part calls core() as it loads,
  // with a function that is given `app`: app.js's names, its state through getters and setters, and what the parts
  // before it gave back. What the function gives back is added to `app` and bound to app.js's names above; app.bind
  // binds a part's own names from `app` at once and again each time another part loads, so by start() every name is bound.
  const PARTS = ['parts/app-text.js', 'parts/app-parts.js', 'parts/app-format.js', 'parts/app-facts.js', 'parts/app-steps.js', 'parts/app-followups.js', 'parts/app-reasons.js', 'parts/app-pins.js', 'parts/app-split.js', 'parts/app-worker.js', 'parts/app-sentence.js', 'parts/app-track.js', 'parts/app-layout.js', 'parts/app-tabs.js', 'parts/app-hold.js', 'parts/app-view.js', 'parts/app-feed.js'];
  const binds = [];
  const app = { ALIVE_MS, CLOCKS, DATES, DENSITIES, FOLD_MS, MOTION_MS, NOTHING, PREFS0, ROW_PX, ROW_SEL,
    SEEN_KEY, SIZES, STALE_MS, STEP_NAMES, STORE_KEY, TABS, TAB_KEY, THEMES, TIME_SENT_KEY, ago, asks, byId,
    chip, counter, doc, drawTabs, submitter, form, goLogin, h, icon, modules, money, motion, now, num, panels, parse, pausedSaid,
    post, prefsOf, stamp, stored, twice, uncounted, undoLine, bind(f) { binds.push(f); f(); } };
  Object.defineProperty(app, 'last', { get: () => last, set: (v) => { last = v; } });
  Object.defineProperty(app, 'layouts', { get: () => layouts, set: (v) => { layouts = v; } });
  Object.defineProperty(app, 'prefs', { get: () => prefs, set: (v) => { prefs = v; } });
  Object.defineProperty(app, 'tab', { get: () => tab, set: (v) => { if (v !== tab) visits += 1; tab = v; } });
  Object.defineProperty(app, 'grid', { get: () => grid });
  Object.defineProperty(app, 'loaded', { get: () => loaded, set: (v) => { loaded = v; } });
  Object.defineProperty(app, 'arranging', { get: () => arranging, set: (v) => { arranging = v; } });
  Object.defineProperty(app, 'tipAt', { get: () => tipAt, set: (v) => { tipAt = v; } });
  Object.defineProperty(app, 'queued', { get: () => queued, set: (v) => { queued = v; } });
  Object.defineProperty(app, 'headMod', { get: () => headMod });
  Object.defineProperty(app, 'failedLoads', { get: () => failedLoads, set: (v) => { failedLoads = v; } });
  Object.defineProperty(app, 'headView', { get: () => headView, set: (v) => { headView = v; } });
  Object.defineProperty(app, 'updatedAt', { get: () => updatedAt, set: (v) => { updatedAt = v; } });
  Object.defineProperty(app, 'alive', { get: () => alive, set: (v) => {
    alive = v;
    const beat = v && v.stream && typeof v.stream.heardAt === 'string' ? v.stream.heardAt : null;
    const ms = beat === null ? NaN : Date.parse(beat);
    if (!Number.isNaN(ms) && !(Date.parse(aliveHeard.at) >= ms)) aliveHeard = { at: beat, seen: now() };
  } });
  Object.defineProperty(app, 'aliveSeenAt', { get: () => aliveSeenAt, set: (v) => { aliveSeenAt = v; } });
  Object.defineProperty(app, 'aliveOld', { get: () => aliveOld, set: (v) => { aliveOld = v; } });
  Object.defineProperty(app, 'feedOpen', { get: () => feedOpen, set: (v) => { feedOpen = v; } });
  Object.defineProperty(app, 'feed', { get: () => feed, set: (v) => { feed = v; } });
  Object.defineProperty(app, 'feedSeq', { get: () => feedSeq, set: (v) => { feedSeq = v; } });
  Object.defineProperty(app, 'dataAsked', { get: () => dataAsked, set: (v) => { dataAsked = v; } });
  Object.defineProperty(app, 'view', { get: () => view, set: (v) => { view = v; } });
  function core(fn) {
    Object.defineProperties(app, Object.getOwnPropertyDescriptors(fn(app)));
    ({ PAGE, address, answerer, applyLayout, arrangeSoon, behind, buildHead, cap, change, clip, clock,
      depPicked, depRef, details, draw, drawHead, dur, earlierTip, failure, failureLine, failureShort, findingText,
      findings, splitNotBuilt, fixNow, flip, follow, fresh, goTo, idsOf, inRow, issueLink, joined, judged, keep, keptGet,
      keptScope, lay, lengthDrag, lengthOk, list, loopEnd, machineWord, machineState, modelName, move, output, overlay,
      pageOf, panelFaults, panelHref, param, params, partOf, pickRepo, project, projectSort, readLayout, refresh,
      refusal, restart, restartHere, retryText, reviewChip, rowsAbove, save, say, setLength, setTab,
      shownAgain, since, skeleton, stateBlock, survived, tabFromAddress, anchored, tabOf, tag, testProgress, tick, tip, toggle,
      took, tokCount, tokenSum, tool, track, trackDetail, trackShell, filedOf, unread, verdictSaid, wantOf, watchMotion, watchView, when, widthsOf,
      watchPanel, wireTips } = app);
    binds.forEach((f) => f());
  }
  // A panel file's parts (parts/<file>-*.js, panels/index.js DASH_PARTS): part() keeps each by its name as it loads,
  // and use() runs it with what the panel file shares. A part that did not load stops the panel file, which names it.
  const panelParts = new Map();
  function part(name, fn) { panelParts.set(name, fn); }
  function use(name, shared) {
    if (!panelParts.has(name)) throw new Error(`parts/${name}.js did not load`);
    return panelParts.get(name)(shared);
  }
  // The control record a panel file was answered with goes to every other panel file that keeps one (the Board's and
  // the Rules'), in this tab and the page's other tabs (parts/app-pins.js), so a whole `control order` from either starts from the newest pins. While a change of one is out for a
  // project, an order or an unpin from another for that project waits: both would start from the same pins. A change
  // out for another project holds none (each project has its own pins). stale(f, repo, rec): f, an Undo marked
  // with the pins it was made for (an older Board kept one as the last change), no longer holds with rec's pins. back: parts/app-pins.js.
  const ctlHear = new Set(), ctlIdle = new Set(), pinsText = (rec) => (rec && typeof rec === 'object' ? JSON.stringify((Array.isArray(rec.order) ? rec.order : []).map(String)) : null);
  const ctlOut = new Map();  // project: how many changes to it are out
  const control = {
    stale(f, repo, rec) { return Boolean(f) && f.repo === repo && Object.prototype.hasOwnProperty.call(f, 'pins') && f.pins !== pinsText(rec); },
    hear(fn) { ctlHear.add(fn); },
    idle(fn) { ctlIdle.add(fn); },
    // holds: the answer is to Pause, Resume or Stop (the Board's hear()).
    answered(from, repo, rec, at, holds) { ctlHear.forEach((f) => { if (f !== from) f(repo, rec, at, holds === true); }); },
    sending(by, repo) {
      const n = (ctlOut.get(repo) || 0) + by;
      if (n > 0) ctlOut.set(repo, n); else { ctlOut.delete(repo); if (by < 0) ctlIdle.forEach((f) => f(repo)); }
    },
    out: (repo) => (ctlOut.get(repo) || 0) > 0,
  };
  // Keep the short delay across failed reconnects until the service returns.
  let feedRetry = RETRY_MS;
  function openFeed(repo, receive, closed) {
    const scheme = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
    const query = repo ? '?repo=' + encodeURIComponent(repo) : '';
    const socket = new window.WebSocket(`${scheme}//${window.location.host}/ws/feed${query}`);
    socket.addEventListener('open', () => { feedRetry = 3000; });
    socket.onclose = () => closed(feedRetry);
    socket.addEventListener('message', (event) => {
      const [type, data] = JSON.parse(event.data);
      if (type === 'snapshot' || type === 'panel' || type === 'updated') receive(type, data);
    });
    return socket;
  }

  window.DASH_APP = { openFeed, post, panel, head, start, core, part, use, control, goLogin, parts: PARTS, money, stamp, ago, form, chip, heightOnlyWatch, median, ruleChip, stepAt, stepState, currentFile, NO_ANSWER, MOTION_MS, DEPENDS_MAX, partData: (id) => app.partData(id), get overlay() { return overlay; },
    timezone, schedule, zoneLink, batchTime, stateLabel, machineStateLabel, machineTone, MACHINE_LIMIT, parse, parseStamp,
    oldReading, textOrStatus, get tab() { return tab; }, get visits() { return visits; }, get joined() { return joined; }, get text() { return findingText; }, get splitUmbrella() { return app.splitUmbrella; } };
}());
