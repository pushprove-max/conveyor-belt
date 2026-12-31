// SPDX-License-Identifier: Apache-2.0
// How many cards a batch of the self-heals list or a docs sweep files, for the batch sheet's button (parts/heals-page.js, which asks
// for it by name: DASH_APP.use). The page does not count them: it asks the build machine, `conveyor.sh heals batch|docs
// <area | -> --count <id>...` (healsbatch(), lib/heals.sh), which prints the number from the batch's own packing and
// waits, and files nothing. Sets larger than healsMax.batch (400) are partitioned by primary file into sequential
// waves of at most 400 IDs (partitionWaves), counted sequentially and summed. The answer is kept in the sheet
// (sh.count) by that wave partition's key. A redraw or a new snapshot with the same set asks nothing; at most one ask
// of a sheet is on its way, and none while the sheet's filing is. It also holds the Self-heals page's other rules that
// take data and return data: wave filing orchestration, wave titles, sheet quick-keep, smart selection, per-project action chunking, the
// harm button's label, the sheet a selection opens, the filing limit and an area's age parts.
(() => {
  'use strict';
  const fileOf = (p) => (typeof p === 'string' ? p.replace(/:[0-9]+(?:[–-][0-9]+)?$/, '') : '');
  const primaryFileOf = (x) => (x && typeof x === 'object' ? fileOf(x.place || x.file || '') : '');
  const idOf = (x) => (typeof x === 'string' ? x : (x && x.e && typeof x.e.id === 'string' ? x.e.id : (x && typeof x.id === 'string' ? x.id : '')));
  const capOf = (max, fallback) => (Number.isInteger(max) && max > 0 ? max : fallback);
  // Partition kept entries into sequential waves of at most max (default healsMax.batch, 400) IDs: group by primary
  // file in first-seen order so same-file entries stay together in one wave whenever a file's group fits (first-fit);
  // a single file with more than max entries slices into sequential chunks of max. Preserves items[0] as waves[0][0].
  function partitionWaves(items, max) {
    if (!Array.isArray(items) || !items.length) return [];
    const cap = capOf(max, most()), groups = new Map();
    for (const item of items) {
      const f = primaryFileOf(item);
      let g = groups.get(f);
      if (!g) { g = []; groups.set(f, g); }
      g.push(item);
    }
    const waves = [];
    for (const g of groups.values()) {
      if (g.length <= cap) {
        const slot = waves.find((w) => w.length + g.length <= cap);
        if (slot) slot.push(...g);
        else waves.push(g.slice());
      } else {
        for (let i = 0; i < g.length; i += cap) waves.push(g.slice(i, i + cap));
      }
    }
    return waves;
  }
  // The count for the sheet sh, which keeps items (entry rows or entry ids): a number, or null while it is asked,
  // while a filing or an ask of another set is on its way, or when any wave answered no count (a refusal, no answer
  // or other text: the set is not asked again). Sets above most() are partitioned by primary file into sequential
  // <= most() waves and summed, tracking c.wave and c.waves for live progress. filing: boolean or () => boolean;
  // post: the page's POST; redraw: called when wave progress advances or the ask ends.
  function countOf(sh, items, filing, post, redraw) {
    if (!Array.isArray(items) || !items.length) return 0;
    const waves = partitionWaves(items);
    const waveIds = waves.map((w) => w.map(idOf));
    const key = waveIds.map((ids) => ids.slice().sort().join(',')).join('|');
    const c = sh.count || (sh.count = { key: null, n: null, flying: false, wave: 0, waves: 0 });
    if (c.key === key) return c.n;
    const isBusy = () => (typeof filing === 'function' ? Boolean(filing()) : Boolean(filing));
    if (c.flying || isBusy()) return null;
    Object.assign(c, { key, n: null, flying: true, wave: 1, waves: waveIds.length });
    const cmd = sh.list === 'docs' ? 'docs' : 'batch';
    let total = 0;
    const step = (i) => {
      if (i >= waveIds.length) {
        c.flying = false; c.n = total; c.wave = 0;
        redraw();
        return;
      }
      if (i > 0) {
        if (isBusy()) { c.flying = false; c.key = null; c.n = null; c.wave = 0; redraw(); return; }
        c.wave = i + 1;
        redraw();
      }
      post('control', { action: 'heals', args: [cmd, sh.area || '-', '--count', ...waveIds[i]], repo: sh.repo })
        .then((res) => res.text().then((t) => (res.ok && /^[0-9]+$/.test(String(t).trim()) ? Number(String(t).trim()) : null)))
        .catch(() => null)
        .then((n) => {
          if (n === null) { c.flying = false; c.n = null; c.wave = 0; redraw(); return; }
          total += n;
          step(i + 1);
        });
    };
    step(0);
    return null;
  }
  // Drop filedKeys from a sheet's keys array and keep Set while preserving all unfiled kept and left-out entries.
  function retainUnfiled(keys, keep, filedKeys) {
    const done = new Set(filedKeys || []);
    const kept = keep instanceof Set ? keep : new Set(keep || []);
    return {
      keys: (Array.isArray(keys) ? keys : []).filter((k) => !done.has(k)),
      keep: new Set(Array.from(kept).filter((k) => !done.has(k))),
    };
  }
  // Run filing waves sequentially via sendWave(wave, index, total) -> Promise<{ ok, said, noAnswer }>, reporting
  // live wave progress and stopping on the first failure or unanswered wave so only unfiled entries remain.
  async function runWaves(waves, sendWave, hooks = {}) {
    const list = Array.isArray(waves) ? waves : [], total = list.length;
    const filedItems = [], said = [];
    for (let i = 0; i < total; i += 1) {
      const wave = list[i];
      if (typeof hooks.onProgress === 'function') hooks.onProgress(i + 1, total);
      const res = await sendWave(wave, i, total);
      if (!res || res.noAnswer) {
        return {
          status: 'no-answer', waveIndex: i, total, filedWaves: i, filedItems,
          pendingWave: wave, laterItems: list.slice(i + 1).flat(), said,
        };
      }
      if (!res.ok) {
        return {
          status: 'failed', waveIndex: i, total, filedWaves: i, filedItems,
          failedWave: wave, remainingItems: list.slice(i).flat(), error: res.said || '', said,
        };
      }
      filedItems.push(...wave);
      if (res.said) said.push(...String(res.said).split('\n').map((s) => s.trim()).filter(Boolean));
      if (typeof hooks.onWaveOk === 'function') hooks.onWaveOk(wave, i, total);
    }
    return { status: 'ok', total, filedWaves: total, filedItems, remainingItems: [], said };
  }
  const TITLE_MAX = 200;
  function fitTitle(base, suffix, cap) {
    if (!suffix) return base.slice(0, cap).trim();
    const room = cap - suffix.length;
    if (room <= 0) return suffix.trim().slice(0, cap).trim();
    const head = base.length > room ? base.slice(0, room).trimEnd() : base;
    return head ? `${head}${suffix}` : suffix.trim().slice(0, cap).trim();
  }
  // Title for one batch or docs wave: auto titles reflect that wave's entry count (and wave number when multi-wave);
  // custom titles get a "(wave i of n)" suffix when multi-wave. Clamped to maxLen (default 200, healsbatch's cap).
  function waveTitle(opts) {
    const o = opts || {}, cap = capOf(o.maxLen, TITLE_MAX);
    const total = Number.isInteger(o.totalWaves) && o.totalWaves > 1 ? o.totalWaves : 1;
    const waveNum = Math.min(total, Math.max(1, (Number.isInteger(o.waveIndex) ? o.waveIndex : 0) + 1));
    if (o.customTitle !== null && o.customTitle !== undefined) {
      const base = String(o.customTitle).trim();
      return base ? fitTitle(base, total > 1 ? ` (wave ${waveNum} of ${total})` : '', cap) : '';
    }
    const n = Number.isFinite(o.waveCount) && o.waveCount > 0 ? Math.floor(o.waveCount) : 0;
    const entries = `${n} ${n === 1 ? 'entry' : 'entries'}`;
    const base = `${o.docs ? 'Docs sweep' : 'Self-heals batch'}: ${String(o.areaName || '').trim() || 'no area'}`;
    const suffix = total > 1 ? ` (wave ${waveNum} of ${total}, ${entries})` : ` (${entries})`;
    return fitTitle(base, suffix, cap);
  }
  // Sheet quick-keep selection over ordered row keys: first100, first400 (capped at max), all, or none.
  function quickKeep(keys, mode, max) {
    const list = Array.isArray(keys) ? keys : [], cap = capOf(max, most());
    if (mode === 'none') return new Set();
    if (mode === 'all') return new Set(list);
    if (mode === 'first100') return new Set(list.slice(0, 100));
    if (mode === 'first400') return new Set(list.slice(0, cap));
    return new Set(list);
  }
  // Visible-page checkbox state for the currently rendered keys against the selected Set.
  function visiblePageState(selected, visibleKeys) {
    const list = Array.isArray(visibleKeys) ? visibleKeys : [];
    const sel = selected instanceof Set ? selected : new Set(selected || []);
    let hits = 0;
    for (const k of list) if (sel.has(k)) hits += 1;
    return { count: list.length, checked: list.length > 0 && hits === list.length, indeterminate: hits > 0 && hits < list.length };
  }
  // Smart selection update over current selection, visible page keys, and all matching keys.
  // page-on and page-off toggle only the visible page (keeping off-page checks); first400 replaces with 1 clean wave;
  // all selects all matching; clear empties the selection.
  function pickKeys(current, visibleKeys, allKeys, mode, waveMax) {
    const next = new Set(current instanceof Set ? current : (current || []));
    const vis = Array.isArray(visibleKeys) ? visibleKeys : [];
    const all = Array.isArray(allKeys) ? allKeys : [];
    const cap = capOf(waveMax, most());
    if (mode === 'page-on') { vis.forEach((k) => next.add(k)); return next; }
    if (mode === 'page-off') { vis.forEach((k) => next.delete(k)); return next; }
    if (mode === 'first400') return new Set(all.slice(0, cap));
    if (mode === 'all') return new Set(all);
    if (mode === 'clear') return new Set();
    return next;
  }
  function wavesOf(items, max) {
    const waves = [], cap = capOf(max, 1);
    for (let i = 0; i < items.length; i += cap) waves.push(items.slice(i, i + cap));
    return waves;
  }
  // Group rows by project and slice each project into sequential waves of at most max (default 1) for send() (harm, drop, fixed, again).
  function actionWaves(rows, max) {
    if (!Array.isArray(rows) || !rows.length) return [];
    const by = new Map(), steps = [];
    for (const r of rows) {
      if (!r || !r.e) continue;
      const repo = r.e.repo;
      let xs = by.get(repo);
      if (!xs) { xs = []; by.set(repo, xs); }
      xs.push(r);
    }
    by.forEach((xs, repo) => wavesOf(xs, max).forEach((wave) => steps.push([repo, wave])));
    return steps;
  }
  // The label of the selection bar's harm button for the kinds of the checked rows: Queue N harm cards when each is a
  // Real bug (kind harm), else Move up to harm. plural: the page's count formatter (parts/heals-page.js). Plain data: no
  // row is drawn to choose it.
  const upLabel = (kinds, plural) => (kinds.length && kinds.every((k) => k === 'harm') ? `Queue ${plural(kinds.length, 'harm card', 'harm cards')}` : 'Move up to harm');
  // What a selection bar's sheet opens with, for the checked rows rs ({ key, e: { repo, area } }): one project (repos
  // is how many projects they are in; a bar with more than one files no card), the area with the most entries checked
  // (null for no area; the first of a tie, by order of rs) and every key checked, those of other areas too. Plain data,
  // used by the Self-heals bar (parts/heals-page.js) and the Docs bar (parts/heals-docs.js). No row: null.
  function sheetOf(rs) {
    if (!rs.length) return null;
    // Each area's count and first row, in one pass: a bar redraws with every row checked.
    const by = new Map();
    rs.forEach((r) => { const k = r.e.area || '', a = by.get(k); if (a) a.n += 1; else by.set(k, { n: 1, first: r }); });
    let top = null;
    by.forEach((a) => { if (!top || a.n > top.n) top = a; });
    top = top.first;
    return { repos: new Set(rs.map((r) => r.e.repo)).size, repo: top.e.repo, area: top.e.area || null, keys: rs.map((r) => r.key) };
  }
  // The most entry ids one filing of the batch sheet, or one count of it (countOf), may send: the host refuses more
  // (heals batch|docs, .claude/scripts/dashboard_server_control.py), read from the Board's one copy of the control's
  // limits (DASH_APP.healsMax, parts/heals-audit.js). overBy(n): how many of n kept entries are past it, 0 when none.
  const most = () => window.DASH_APP.healsMax.batch, overBy = (n) => Math.max(0, n - most());
  // An area card's age line (ageLine(), parts/heals-page.js): the entries rs ({age, stays}, age in days or null) in three
  // parts by age, for days d, the days an entry stays unseen (a number, or null when not read). The parts end at whole
  // days, at least a day apart, and the last holds every older entry. Under 3 days, whole days would put the second end
  // at or past the day an entry leaves (healsexpiry(), conveyor/lib/heals.sh), so the parts end at thirds of the days, in
  // hours. ends: the two ends in unit ('day' or 'hour'; null with no days); unread: entries of no age, or all with no
  // days; stay: the Real bugs, which never expire and are in no part.
  function ageParts(rs, d) {
    const parts = [0, 0, 0], whole = d >= 3;
    const b1 = d ? (whole ? Math.floor(d / 3) : d / 3) : null, b2 = d ? (whole ? Math.max(b1 + 1, Math.floor((2 * d) / 3)) : (2 * d) / 3) : null;
    let unread = 0, stay = 0;
    rs.forEach((r) => { if (r.stays) stay += 1; else if (r.age === null || !d) unread += 1; else parts[r.age < b1 ? 0 : r.age < b2 ? 1 : 2] += 1; });
    const unit = !d ? null : whole ? 'day' : 'hour', ends = !d ? null : whole ? [b1, b2] : [Math.round(b1 * 24), Math.round(b2 * 24)];
    return { parts, unread, stay, unit, ends };
  }
  // Active Self-heals entry count of declined part data d: when the full heals list is loaded, counts live entries not
  // locally removed (gone, a Set of "repo:id" keys); otherwise reads the compact healsSummary via summaryCount (0 when
  // absent). Reads d.heals at most once so a getter sees one read per cache miss.
  function activeCount(d, gone, summaryCount) {
    if (!d || typeof d !== 'object') return 0;
    const hs = d.heals;
    if (Array.isArray(hs)) {
      let n = 0;
      for (const x of hs) {
        if (!x || typeof x !== 'object' || !Array.isArray(x.entries)) continue;
        for (const e of x.entries) if (e && (!gone || !gone.has(`${e.repo}:${e.id}`))) n += 1;
      }
      return n;
    }
    const s = typeof summaryCount === 'function' ? summaryCount(d) : null;
    return typeof s === 'number' ? s : 0;
  }
  const DROPPED_PAGE = 50;  // dropped entries drawn per page in the Self-heals Dropped entries list
  // The newest page of dropped entries to render: sorted newest drop first (entries with no dropped.time last, tied
  // timestamps ordered by repo then id), sliced to limit (defaulting to step, DROPPED_PAGE). Returns { items, total,
  // shown, remaining, next }: total is the full count for the toggle button; next is what the next Show more reveals.
  function droppedPage(gone, limit = DROPPED_PAGE, step = DROPPED_PAGE) {
    const all = Array.isArray(gone) ? gone.filter((e) => e && e.dropped) : [];
    const size = Number.isInteger(step) && step > 0 ? step : DROPPED_PAGE;
    const cap = Number.isInteger(limit) && limit > 0 ? limit : size;
    const sorted = all.sort((a, b) => String(b.dropped.time || '').localeCompare(String(a.dropped.time || ''))
      || String(a.repo || '').localeCompare(String(b.repo || ''))
      || String(a.id || '').localeCompare(String(b.id || '')));
    const items = sorted.slice(0, cap), total = sorted.length, shown = items.length, remaining = total - shown;
    return { items, total, shown, remaining, next: Math.min(size, remaining) };
  }
  // Whether a moved-up-to-harm entry has a stuck card (blocked or no record, with a dropped harm record that Queue
  // again can act on: again !== false).
  function isStuckHarm(e) {
    if (!e || !e.dropped || e.dropped.why !== 'harm' || e.again === false) return false;
    return e.dropped.state === 'blocked' || e.dropped.state === 'no record';
  }
  // Promoted Moved up to harm (30d) order: stuck cards (Queue again) first, then newest drop time, repo, id.
  function sortHarms(harms) {
    const all = Array.isArray(harms) ? harms.filter((e) => e && e.dropped) : [];
    return all.sort((a, b) => Number(isStuckHarm(b)) - Number(isStuckHarm(a))
      || String(b.dropped.time || '').localeCompare(String(a.dropped.time || ''))
      || String(a.repo || '').localeCompare(String(b.repo || ''))
      || String(a.id || '').localeCompare(String(b.id || '')));
  }
  // Filter dropped history entries by drop reason (all, harm, fixed, expired, dropped) and search query (finding,
  // card or issue).
  function filterDropped(gone, opts = {}) {
    const all = Array.isArray(gone) ? gone.filter((e) => e && e.dropped) : [];
    const why = typeof opts.why === 'string' && opts.why ? opts.why : 'all';
    const q = String(opts.q || '').trim().toLowerCase().replace(/^#/, '');
    return all.filter((e) => (why === 'all' || e.dropped.why === why)
      && (!q || [e.finding, e.card, e.issue ? String(e.issue) : ''].some((s) => String(s || '').toLowerCase().includes(q))));
  }
  // The last sort has project totals only. Match projects against their current lists.
  function logProject(x, kind) {
    if (kind === 'docs') return !!x.docs?.entries?.length;
    if (kind === 'harm') return !!x.entries?.some((e) => e?.effect === 'harm')
      || !!x.dropped?.some((e) => e?.dropped?.why === 'harm' && !e.dropped.ended);
    if (kind === 'heals') return !!x.entries?.some((e) => e && e.effect !== 'harm');
    return true;
  }
  function filterAreas(areas, query, sort, label) {
    const q = query.trim().toLowerCase();
    const groups = areas.filter((a) => label(a.area).toLowerCase().includes(q));
    if (sort === 'Area name') groups.sort((a, b) => label(a.area).localeCompare(label(b.area)));
    if (sort === 'Most real bugs') {
      const bugs = (a) => a.rs.filter((r) => r.kind === 'harm').length;
      groups.sort((a, b) => bugs(b) - bugs(a));
    }
    return groups;
  }
  // Split sorted area groups into Ready to batch (at or above threshold) and Below threshold.
  function splitAreas(areas, ready = 10) {
    const out = { ready: [], below: [] };
    (Array.isArray(areas) ? areas : []).forEach((a) => {
      if (a && Array.isArray(a.rs)) (a.rs.length >= ready ? out.ready : out.below).push(a);
    });
    return out;
  }
  // Parse an issue or card reference from a heals control reply ("filed #301", "card c123", etc.).
  function parseCardRef(text) {
    const s = String(text || '');
    const issue = /#([1-9][0-9]*)\b/.exec(s);
    if (issue) return `#${issue[1]}`;
    const card = /\bcard\s+([A-Za-z0-9_.-]+)\b/i.exec(s);
    return card ? card[1] : '';
  }
  // Action-specific ACT_FEEDBACK labels for Self-heals send() actions (harm, drop, fixed, again).
  function actionMeta(act, rs) {
    const n = Array.isArray(rs) ? rs.length : 1;
    const allHarm = act === 'harm' && n > 0 && rs.every((r) => r && r.kind === 'harm');
    if (act === 'again') {
      return { running: 'Queuing', done: () => 'Queued again', noun: ['card', 'cards'],
        itemWords: ['queued', 'not queued', 'not sent'],
        rowWords: { waiting: 'Waiting', filing: 'Queuing', filed: 'Queued', notFiled: 'Not queued', notSent: 'Not sent' } };
    }
    if (act === 'harm') {
      return { running: allHarm ? 'Queuing' : 'Moving up',
        done: (k) => (allHarm ? `${k} ${k === 1 ? 'harm card' : 'harm cards'} queued` : `${k} ${k === 1 ? 'entry' : 'entries'} moved up`),
        noun: ['entry', 'entries'],
        itemWords: ['moved up', 'not moved up', 'not sent'],
        rowWords: { waiting: 'Waiting', filing: allHarm ? 'Queuing' : 'Moving up', filed: allHarm ? 'Queued' : 'Moved up', notFiled: 'Not moved up', notSent: 'Not sent' } };
    }
    return { running: 'Dropping', done: (k) => `${k} ${k === 1 ? 'entry' : 'entries'} dropped`,
      noun: ['entry', 'entries'],
      itemWords: ['dropped', 'not dropped', 'not sent'],
      rowWords: { waiting: 'Waiting', filing: 'Dropping', filed: 'Dropped', notFiled: 'Not dropped', notSent: 'Not sent' } };
  }
  window.DASH_APP.part('heals-cards', () => ({
    fileOf, primaryFileOf, partitionWaves, countOf, retainUnfiled, runWaves, waveTitle, quickKeep,
    visiblePageState, pickKeys, wavesOf, actionWaves, upLabel, sheetOf, parseCardRef, actionMeta,
    MOST: most(), most, overBy, ageParts, activeCount, DROPPED_PAGE, droppedPage,
    isStuckHarm, sortHarms, filterDropped, logProject, filterAreas, splitAreas,
  }));
})();
