// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's batch sheet (parts/heals-page.js asks for it by name, DASH_APP.use, with what it shares). On
// index.html it is a drawer at the right, in the one overlay slot (parts/ct-overlays.js), over the page, which stays drawn
// under it: the list keeps its scroll. Without an overlay slot, it is drawn in place of the page. An
// area's Review batch in either list, the selection bar and the detail panel's Add to the <area> batch
// open it (open). The address names the open sheet (?sheet=<list>|<project>|<area>): Back closes
// it, Forward and a reload open it again with the entries it had, those left out still out (a link: the area's entries, then as it had them once one is left out or added). The owner keeps or leaves out each
// entry (and adds entries of other areas of that project), edits the card's title and level, and files it held or
// queued: `conveyor.sh heals batch|docs <area> --held|--queue --prio P<n> --title <t> <id>...`, the kept entries alone.
(() => {
  let S, h, patch, areaOf, plural, said, pTag, kindPill, notesOf, daysLeft, fixOf, NOT_READ, areaRows, byLeft, holdScroll, liveCtl, onFiled;
  const cardsOf = () => window.DASH_APP.use('heals-cards');
  const OV = () => window.CT_OVERLAYS;
  // The drawer that holds the sheet on Control Tower v2 (index.html), made at its first open; null before it.
  let drawer = null;
  const root = () => (OV() ? drawer : S.el);
  const addrOf = (sh) => `${sh.list}|${sh.repo}|${sh.area || ''}`;
  // shut: the address of a sheet closed here whose Back (history.back(), which comes later) is on its way: until it
  // comes, the address still names it, and it must not open again.
  let shut = null;
  // keys: the entries of the sheet it opens, kept in the history entry (sheetKeys), which Forward and a reload give back.
  function goAddr(set, push, keys) {
    try {
      const u = new URL(window.location.href);
      if (set === null) u.searchParams.delete('sheet'); else u.searchParams.set('sheet', set);
      window.history[push ? 'pushState' : 'replaceState']({ ...(window.history.state || {}), sheet: push ? set : undefined, sheetKeys: push ? keys : undefined, sheetOff: undefined, sheetFor: undefined }, '', u.toString());
    } catch { /* a page opened from a file keeps the sheet for this visit only */ }
  }
  // The sheet's entries changed (an entry of another area added) or an entry was kept or left out: its history entry
  // keeps them (sheetKeys) and the ones left out (sheetOff). A sheet a link opened (its entry has no sheet: its Back
  // leaves the page, so it is not marked as the sheet's own) keeps them under sheetFor, its address.
  function remember(sh) {
    const st = window.history.state || {}, at = addrOf(sh);
    if (st.sheet !== at && S.ctx.param('sheet') !== at) return;
    try { window.history.replaceState({ ...st, ...(st.sheet === at ? {} : { sheetFor: at }), sheetKeys: sh.keys.slice(), sheetOff: sh.keys.filter((k) => !sh.keep.has(k)) }, '', window.location.href); } catch { /* as goAddr */ }
  }
  const strs = (x) => Array.isArray(x) && x.every((k) => typeof k === 'string');
  // The entries the history entry of address want keeps, those of the project on the list now (rows: its list's rows),
  // and those of them left out (off; none when it names none, as a sheet just opened keeps each); null when it keeps
  // none (a link, an address typed, before a change), or keeps a shape other than a list of keys.
  function keptKeys(want, rows, repo) {
    const st = window.history.state, mine = !!st && want !== null && (st.sheet === want || st.sheetFor === want);
    const ks = mine ? st.sheetKeys : null, off = mine ? st.sheetOff : undefined;
    if (!strs(ks) || !(off === undefined || strs(off))) return null;
    return { keys: ks.filter((k) => rows.some((r) => r.key === k && r.e.repo === repo)), off: off || [] };
  }
  // The sheet ends: its own Back takes its address away when the sheet opened it, else the address loses it in place.
  // With no sheet (the list is empty), an address that still names one loses it too: a later entry must not open it.
  function leave(keepKey = null) {
    const at = S.sheet ? addrOf(S.sheet) : S.ctx.param('sheet'), af = window.ACT_FEEDBACK;
    if (S.sheet) {
      for (const held of [true, false]) {
        const k = sheetFbKey(S.sheet, held), st = af?.stateOf?.(k);
        if (k !== keepKey && st && (st.phase === 'bad' || (st.phase === 'lost' && !S.busy))) af.clear(k);
      }
    }
    S.sheet = null;
    if (!at || S.ctx.param('sheet') !== at || shut === at) return;
    if (window.history.state && window.history.state.sheet === at) { shut = at; window.history.back(); } else goAddr(null, false);
  }
  const closeSheet = () => { leave(); S.ctx.redraw(); };
  // The control on the page that opens sheet sh: its area's Review batch, read when the drawer
  // closes (the page may have drawn it again). If the original area has no entries left (after a reload or another
  // filing), fall back to another visible area button of the same project (preferring an area still in the sheet), then
  // the selected Self-heals sub-tab, then any visible focusable control in S.el so Cancel, Self-heals list and Esc
  // never drop focus back to the body.
  const openerOf = (sh) => () => {
    const act = sh.list === 'docs' ? 'heals-docs' : 'heals-batch';
    const btns = Array.from(S.el.querySelectorAll(`[data-act="${act}"]`)).filter((b) => {
      const c = b.closest('[data-area]'), tag = c && c.querySelector('.project-tag');
      return liveCtl(b) && Boolean(c) && (!tag || tag.dataset.project === sh.repo);
    });
    const same = btns.find((b) => (b.closest('[data-area]').dataset.area || null) === (sh.area || null));
    if (same) return same;
    if (btns.length) {
      const pool = S.m ? poolOf(S.m, sh) : [];
      const areas = new Set(sh.keys.map((k) => pool.find((x) => x.key === k)).filter(Boolean).map((r) => r.e.area || null));
      return btns.find((b) => areas.has(b.closest('[data-area]').dataset.area || null)) || btns[0];
    }
    const live = Array.from(S.el.querySelectorAll('button, a[href]')).find(liveCtl);
    if (live) return live;
    const tab = document.querySelector('#subribbon [role="tab"][aria-selected="true"]');
    return liveCtl(tab) ? tab : null;
  };
  // <list>: batch (the self-heals list) or docs (the docs list); <keys>: the entries it starts with, each kept but those
  // of off. count: the last count asked (countOf, parts/heals-cards.js), null before the first.
  const make = (list, repo, area, keys, off = []) => ({ list, repo, area, keys: keys.slice(), keep: new Set(keys.filter((k) => !off.includes(k))), title: null, prio: 'P2', adding: false, note: '', count: null, filedRows: [], fbKey: null });
  const sheetFbKey = (sh, held) => `heals-sheet:${sh.list}:${sh.repo}:${sh.area || '-'}:${held ? 'held' : 'queue'}`;
  const liveSheetRef = (sh, id) => {
    const part = window.DASH_APP?.partData?.('declined');
    const now = part ? listNow({ panels: { declined: { data: part } } }, sh) : null;
    if (!now || !now.held.has(id)) return null;
    const raw = now.held.get(id);
    const ref = typeof raw === 'number' || /^[1-9][0-9]*$/.test(String(raw)) ? `#${raw}` : String(raw);
    return { state: 'filed', ref };
  };
  function open(list, repo, area, keys) {
    shut = null;
    S.sheet = make(list, repo, area, keys);
    if (S.ctx.param('sheet') !== addrOf(S.sheet)) goAddr(addrOf(S.sheet), true, S.sheet.keys.slice());
    else remember(S.sheet);
    S.ctx.redraw();
    const t = root() && root().querySelector('.sh-sheet-title');
    S.ctx.focusQuiet(t);
  }
  // At each draw, before the page: the sheet the address names. None (Back): the sheet ends. Another (Forward, a
  // reload): the entries its history entry keeps (keptKeys) that are still on the list, those left out still left out; a link: that list's entries of
  // the project and area, sorted as the area card and the docs list sort them. A list other than batch or docs, or no
  // such entry now, leaves the address. The drawer of an ended sheet closes.
  function sync() {
    const want = S.ctx.param('sheet'), have = S.sheet ? addrOf(S.sheet) : null;
    if (want !== shut) shut = null;  // the Back of the sheet closed here came
    if (want !== have && shut === null) {
      const [list, repo, ...rest] = String(want || '').split('|'), area = rest.join('|') || null;
      const rows = want && S.m && (list === 'batch' || list === 'docs') ? (list === 'docs' ? S.m.docs : S.m.es) : [];
      const kept = keptKeys(want, rows, repo);
      const ks = kept ? kept.keys : areaRows(rows, repo, area).sort(list === 'docs' ? (x, y) => y.time - x.time : byLeft).map((r) => r.key);
      S.sheet = ks.length ? make(list, repo, area, ks, kept ? kept.off : []) : null;
      if (want !== null && !ks.length) goAddr(null, false);
    }
    if (unshown()) leave();
    if (!S.sheet) hide();
  }
  // A sheet of a project the page does not show now (Show picks another, the address keeping the sheet) ends: drawn,
  // it would hold none of its entries in place of the list of the project picked.
  const unshown = () => Boolean(S.sheet && S.m && !S.m.lists.some((x) => x.repo === S.sheet.repo));
  const hide = () => { if (drawer && OV() && OV().shows(drawer)) OV().close(true); };
  // The list's scroll as the drawer opens, put back as it closes (holdScroll, parts/heals-page.js).
  let restoreScroll = null;
  function hold() { restoreScroll = holdScroll(); }
  function putBack() { const fn = restoreScroll; restoreScroll = null; if (fn) fn(); }
  // The drawer, made once: a close of the slot (Esc, another overlay, a destination) ends the sheet too.
  function drawerOf() {
    if (drawer) return drawer;
    drawer = h('div', 'drawer wide sh-drawer');
    drawer.hidden = true;
    drawer.setAttribute('role', 'dialog'); drawer.setAttribute('aria-modal', 'true');
    // The CSP allows no style attribute: CSSOM. A wheel past either end of the drawer does not go on to the list.
    drawer.style.overflowY = 'auto'; drawer.style.padding = '16px'; drawer.style.overscrollBehavior = 'contain';
    new window.MutationObserver(() => { if (!drawer.hidden) return; if (S.sheet) closeSheet(); putBack(); }).observe(drawer, { attributes: true, attributeFilter: ['hidden'] });
    return drawer;
  }
  // The entries the sheet can hold (its project's, of its list) and those it shows: an entry another filing took off the
  // list leaves it.
  const poolOf = (m, sh) => (sh.list === 'docs' ? m.docs : m.es).filter((r) => r.e.repo === sh.repo);
  function sheetModel(m) {
    const sh = S.sheet, pool = poolOf(m, sh), rs = sh.keys.map((k) => pool.find((r) => r.key === k)).filter(Boolean);
    const kept = rs.filter((r) => sh.keep.has(r.key)), docs = sh.list === 'docs';
    const areaName = sh.area ? areaOf(sh.area).name : 'no area';
    const auto = cardsOf().waveTitle({ docs, areaName, customTitle: null, waveIndex: 0, totalWaves: 1, waveCount: kept.length });
    return { sh, pool, rs, kept, docs, areaName, auto };
  }
  const titleSaid = (v) => (v.sh.title === null ? v.auto : v.sh.title.trim());
  // The sheet drawn, and the sheet (S.sheet) it is of: the same sheet is written in place (patch, heals-page.js), so a
  // refresh or a click keeps its nodes, the caret in its title with them; a sheet just opened takes the body.
  let drawn = null, drawnFor = null;
  // The entries a filing button was armed for (data-arm-for): a first click confirms those entries, never another set.
  const keptOf = (v) => v.kept.map((r) => r.key).join(' ');
  function drawSheet() { // keeps the focus, and a filing button armed by a first click, in its window (twice(), app.js), while the entries kept stay the same
    if (OV()) drawerOf();
    const R = root(), a = document.activeElement, k = a && a.closest && a.closest('.sh-sheet') ? a.dataset.focus || null : null, now = keptOf(sheetModel(S.m));
    // A button armed for other entries loses its mark, so patch() puts in its unarmed copy: the next click asks again.
    const marks = Array.from(R.querySelectorAll('.sh-sheet [data-armed][data-act]'));
    marks.forEach((b) => { if (b.dataset.armFor !== now) delete b.dataset.armed; });
    const armed = marks.filter((b) => b.hasAttribute('data-armed')).map((b) => [b.dataset.act, b.dataset.armEnd]);
    const fresh = sheetEl(S.m);
    // A button armed before its label changed (a count came) loses its mark too, so its copy goes in and is armed again
    // in the same window: kept, the end of its arming would put back the label it was made with (twice(), app.js).
    marks.forEach((b) => { const f = fresh.querySelector(`[data-act="${b.dataset.act}"]`); if (f && f.dataset.label !== b.dataset.label) delete b.dataset.armed; });
    if (drawn && drawnFor === S.sheet && drawn.parentNode === R && R.childNodes.length === 1) patch(drawn, Array.from(fresh.childNodes));
    else { R.replaceChildren(fresh); drawn = fresh; drawnFor = S.sheet; }
    if (OV() && !OV().shows(R)) {
      hold(); R.setAttribute('aria-label', fresh.getAttribute('aria-label'));
      const had = S.el.contains(document.activeElement) ? document.activeElement : null, fall = openerOf(S.sheet);
      OV().dialog(R, 'drawer', R.querySelector('.sh-sheet-title'), () => (liveCtl(had) ? had : fall()));
    }
    armed.map(([x, end]) => [R.querySelector(`.sh-sheet [data-act="${x}"]`), end]).filter(([b]) => b && !b.disabled && !b.hasAttribute('data-armed')).forEach(([b, end]) => { if (end) b.dataset.armEnd = end; b.click(); });
    window.ACT_FEEDBACK?.sync?.(R);
    if (k) S.ctx.focusQuiet(Array.from(R.querySelectorAll('[data-focus]')).find((x) => x.dataset.focus === k));
  }
  // The two filing buttons: off with no entry kept, no title or a filing on its way. Kept sets over healsMax.batch
  // (400) stay enabled and file in sequential file-grouped waves (partitionWaves, parts/heals-cards.js).
  const over = (v) => cardsOf().overBy(v.kept.length);
  const fileOff = (v) => S.busy || !v.kept.length || !titleSaid(v);
  // n: the cards it files, as `heals batch|docs --count` gives it (parts/heals-cards.js), summed across waves when
  // kept exceeds healsMax.batch, null until it comes. Asked once for each set kept, never while filing (S.busy) or
  // after the sheet closes.
  const countNow = (v) => cardsOf().countOf(v.sh, v.kept, () => S.busy || S.sheet !== v.sh, S.ctx.post, () => { if (S.sheet === v.sh) drawSheet(); });
  function sheetEl(m) {
    const v = sheetModel(m), { sh, docs } = v, place = areaOf(sh.area), box = h('section', 'sh-sheet'), cards = cardsOf(), n = countNow(v);
    const af = window.ACT_FEEDBACK, keptSig = keptOf(v);
    for (const held of [true, false]) {
      const k = sheetFbKey(sh, held), st = af?.stateOf?.(k);
      if (st && (st.phase === 'bad' || (st.phase === 'lost' && !S.busy)) && sh.fbKept !== undefined && sh.fbKept !== keptSig) af.clear(k);
    }
    const max = cards.most(), waves = cards.partitionWaves(v.kept);
    box.setAttribute('aria-label', docs ? 'File a docs sweep card' : 'File a batch card');
    const crumb = h('nav', 'sh-crumb'), back = h('button', 'btn btn-quiet sh-crumb-list', 'Self-heals list');
    crumb.setAttribute('aria-label', 'Where this sheet is');
    back.type = 'button'; back.addEventListener('click', closeSheet);
    crumb.append(back, ' › ', h('span', null, place.group), ' › ', h('span', null, place.name));
    const head = h('div', 'sh-sheet-head'), main = h('div', 'sh-head-main'), acts = h('div', 'sh-acts'), foot = h('footer', 'sh-sheet-bar');
    const title = h('h3', 'sh-title sh-sheet-title', docs ? 'File a docs sweep card' : 'File a batch card');
    title.tabIndex = -1;
    main.append(title, h('p', 'sh-lede', docs ? 'The entries you keep here are filed in docs sweep cards, as many as the build machine makes of them, to make the docs match what users see. An entry you leave out stays on the docs list.'
      : 'The entries you keep here are filed in batch cards, as many as the build machine makes of them. An entry you leave out stays on the list.'));
    const cancel = h('button', 'btn btn-quiet', 'Cancel'), held = h('button', 'btn', 'File held'), queue = h('button', 'btn btn-primary', docs ? `File ${n === null ? 'docs sweep cards' : plural(n, 'docs sweep card', 'docs sweep cards')} and queue` : `File ${n === null ? 'batch cards' : plural(n, 'batch card', 'batch cards')} and queue`);
    cancel.type = 'button'; cancel.dataset.act = 'sheet-cancel'; cancel.addEventListener('click', closeSheet);
    [[held, 'held', 'Click again to file it held'], [queue, 'queue', 'Click again to file and queue it']].forEach(([b, how, ask]) => {
      b.type = 'button'; b.dataset.act = `sheet-${how}`; b.dataset.focus = `sheet-${how}`; b.dataset.label = b.textContent; b.disabled = fileOff(v);
      S.ctx.twice(b, 'spend', ask, () => fileSheet(how === 'held'));
      b.addEventListener('click', () => { if (b.hasAttribute('data-armed')) b.dataset.armFor = keptOf(sheetModel(S.m)); });
      window.ACT_FEEDBACK?.apply?.(b, sheetFbKey(sh, how === 'held'));
    });
    acts.append(cancel, held, queue);
    const close = h('button', 'btn btn-quiet', 'Close');
    close.type = 'button';
    close.addEventListener('click', closeSheet);
    main.prepend(h('span', 'vfy-label', 'Batch Card Sheet'));
    head.append(main, close);
    // The footer (sticky, ct-floor.css: it stays in view as the entries scroll): the project, the entries kept, the cards
    // they make once counted, and the filing buttons: the project a measure, the entries and the cards count tiles.
    const T = S.ctx.text, facts = h('p', 'sh-sheet-said fact-row');
    facts.append(T.measure('Project', sh.repo), T.count(v.kept.length, `${v.kept.length === 1 ? 'entry' : 'entries'} kept`),
      ...(n === null ? [] : [T.count(n, `${n === 1 ? 'card' : 'cards'} estimated`)]),
      ...(sh.count && sh.count.flying && sh.count.waves > 1 ? [h('span', 'sh-hint sh-count-wave', `Counting wave ${sh.count.wave} of ${sh.count.waves}…`)] : []));
    foot.append(facts, acts);
    if (over(v)) {
      const overRow = h('div', 'sh-hint sh-sheet-over');
      const keepOne = h('button', 'btn btn-quiet', `Keep first ${max}`);
      keepOne.type = 'button'; keepOne.dataset.act = 'sheet-keep-wave'; keepOne.dataset.focus = 'keep-wave'; keepOne.disabled = S.busy;
      keepOne.addEventListener('click', () => {
        sh.keep = cardsOf().quickKeep(sheetModel(S.m).kept.map((r) => r.key), 'first400');
        remember(sh); drawSheet();
      });
      overRow.append(`Over ${max} entries: files in ${plural(waves.length, 'wave', 'waves')} of up to ${max}. `, keepOne);
      foot.append(overRow);
    }
    // The host's answer, its backticks as code spans (said, linkless), as the page's note draws it.
    const note = said(h('p', 'sh-note'), sh.note, {}, true);
    note.setAttribute('aria-live', 'polite');
    const split = h('div', 'sh-split sh-sheet-split');
    split.append(sheetCard(v), sheetEntries(v));
    box.append(crumb, head, note, split, foot);
    return box;
  }
  // Add leaves its list with its entry, so the focus goes to that entry's check box among the entries kept, the drawer
  // scrolled to it: the check box is above the list of other areas, out of view after a scroll down that list.
  function addEntry(sh, key) {
    sh.keys.push(key); sh.keep.add(key); remember(sh); drawSheet();
    S.ctx.focusInto(Array.from(root().querySelectorAll('.sh-sheet [data-focus]')).find((x) => x.dataset.focus === `keep:${key}`));
  }
  function keepGroupEl(v) {
    const { sh } = v, max = cardsOf().most(), keepGroup = h('div', 'sh-keep-group');
    keepGroup.setAttribute('role', 'group'); keepGroup.setAttribute('aria-label', 'Keep entries');
    keepGroup.append(h('span', 'sh-keep-label', 'Keep:'));
    // The sheet is written in place, so each control that it keeps reads the sheet as it is now (sheetModel), not v.
    [['first100', 'First 100', 'sheet-keep-100', 'keep-100'], ['first400', `First ${max}`, 'sheet-keep-400', 'keep-400'],
      ['all', 'All', 'sheet-keep-all', 'keep-all'], ['none', 'None', 'sheet-keep-none', 'keep-none']].forEach(([mode, label, act, focus]) => {
      const b = h('button', 'btn btn-quiet', label);
      b.type = 'button'; b.dataset.act = act; b.dataset.focus = focus; b.disabled = S.busy || !v.rs.length;
      b.addEventListener('click', () => {
        sh.keep = cardsOf().quickKeep(sheetModel(S.m).rs.map((r) => r.key), mode);
        remember(sh); drawSheet();
      });
      keepGroup.append(b);
    });
    return keepGroup;
  }
  function sheetEntries(v) {
    const { sh, docs } = v, what = docs ? 'the card' : 'the batch', side = h('div', 'sh-list sh-sheet-entries'), top = h('div', 'sh-sheet-top');
    const more = h('button', 'btn btn-quiet', 'Add from other areas');
    more.type = 'button'; more.dataset.act = 'sheet-more'; more.dataset.focus = 'more'; more.setAttribute('aria-expanded', String(sh.adding));
    more.addEventListener('click', () => { sh.adding = !sh.adding; drawSheet(); });
    top.append(h('strong', 'sh-sheet-n', `Entries kept ${v.kept.length} of ${v.rs.length}`), keepGroupEl(v), more);
    const ul = h('ul', 'sh-rows'), af = window.ACT_FEEDBACK, fbKey = sh.fbKey;
    const renderEntryRow = (r, isFiledCopy) => {
      const on = !isFiledCopy && sh.keep.has(r.key), li = h('li', `sh-row sh-sheet-row af-card${on ? '' : ' is-out'}`), box = h('input', 'sh-check'), main = h('div', 'sh-row-main');
      li.dataset.key = isFiledCopy ? `filed:${r.key}` : r.key;
      box.type = 'checkbox'; box.checked = on; box.disabled = isFiledCopy; box.dataset.focus = `keep:${r.key}`; box.setAttribute('aria-label', `Keep in ${what}: ${r.title}`);
      if (!isFiledCopy) box.addEventListener('change', () => { if (box.checked) sh.keep.add(r.key); else sh.keep.delete(r.key); remember(sh); drawSheet(); });
      const t = h('p', 'sh-open');
      t.append(h('code', 'sh-key', r.e.id), pTag(r.level), said(h('span', 'sh-row-title'), r.title, r.e));
      const slot = fbKey ? af?.rowState(li, fbKey, r.e.id, liveSheetRef(sh, r.e.id)?.ref || '', r.e.repoUrl, false) : null;
      const meta = h('p', 'sh-row-meta');
      if (!docs) meta.append(kindPill(r.kind));
      meta.append(h('code', 'sh-at', r.place || `file ${NOT_READ}`), h('span', 'sh-row-area', r.e.area || 'No area'));
      if (!docs) meta.append(h('span', 'sh-left-n', daysLeft(r)));
      main.append(t, meta);
      if (slot) main.append(slot);
      const fix = fixOf(r.e);
      if (fix) main.append(said(h('p', 'sh-fix'), `Fix: ${fix}`, r.e));
      main.append(...notesOf(r.e));
      li.append(box, main);
      ul.append(li);
    };
    (sh.filedRows || []).filter((r) => !sh.keys.includes(r.key)).forEach((r) => renderEntryRow(r, true));
    v.rs.forEach((r) => renderEntryRow(r, false));
    if (!v.rs.length && !(sh.filedRows || []).length) ul.append(h('li', 'sh-none', 'No entry of this card is on the list now.'));
    side.append(top, ul);
    if (sh.adding) {
      const others = v.pool.filter((r) => (r.e.area || null) !== (sh.area || null) && !sh.keys.includes(r.key)), add = h('ul', 'sh-rows sh-sheet-more');
      add.setAttribute('aria-label', 'Entries of other areas');
      others.forEach((r) => {
        const li = h('li', 'sh-row sh-doc'), main = h('div', 'sh-row-main'), b = h('button', 'btn btn-quiet', 'Add');
        li.dataset.key = r.key;
        main.append(said(h('span', 'sh-row-title'), r.title, r.e), h('p', 'sh-row-meta', r.e.area || 'No area'));
        b.type = 'button'; b.dataset.act = 'sheet-add'; b.setAttribute('aria-label', `Add to ${what}: ${r.title}`);
        b.addEventListener('click', () => addEntry(sh, r.key));
        li.append(main, b);
        add.append(li);
      });
      if (!others.length) add.append(h('li', 'sh-none', 'No entry of another area is on the list.'));
      side.append(add);
    }
    side.append(h('p', 'sh-sheet-foot', docs ? 'An entry you leave out stays on the docs list.' : 'An entry you leave out stays on the list with its days left.'));
    return side;
  }
  function sheetCard(v) {
    const { sh, docs } = v, card = h('aside', 'sh-detail sh-sheet-card'), name = h('input', 'sh-search sh-sheet-name'), prio = h('select', 'sh-sort sh-sheet-prio');
    card.setAttribute('aria-label', 'The card');
    name.type = 'text'; name.maxLength = 200; name.value = sh.title === null ? v.auto : sh.title; name.dataset.focus = 'name';
    // The title is the owner's once edited; until then it follows the count kept. The buttons follow it as it is typed.
    name.addEventListener('input', () => {
      sh.title = name.value;
      const off = fileOff(sheetModel(S.m));
      root().querySelectorAll('.sh-sheet [data-act="sheet-held"], .sh-sheet [data-act="sheet-queue"]').forEach((b) => { b.disabled = off; });
    });
    ['P1', 'P2', 'P3'].forEach((p) => { const o = h('option', null, p); o.value = p; o.selected = sh.prio === p; prio.append(o); });
    prio.dataset.focus = 'prio';
    prio.addEventListener('change', () => { sh.prio = prio.value; });
    const lt = h('label', 'sh-sheet-field', 'Card Title'), lp = h('label', 'sh-sheet-field', 'Priority');
    lt.append(name); lp.append(prio);
    const dl = h('dl', 'sh-facts'), dd = h('dd', null);
    // A sheet of no area sends '-': the engine then labels the card as healsbatch() does (filearea(), lib/areas.sh).
    dd.append(sh.area ? h('code', null, sh.area)
      : 'Set when filed: the area of the file that the entry added first names, else the other area of the pack\'s area map. With no map, none.');
    dl.append(h('dt', null, 'Area label'), dd);
    const files = new Map(), fileOf = cardsOf().fileOf;
    // Each file an entry names (its place and each other place it quotes), counted once for the entry.
    v.kept.forEach((r) => new Set(r.place ? [r.place, ...r.also].map(fileOf) : [`file ${NOT_READ}`]).forEach((f) => files.set(f, (files.get(f) || 0) + 1)));
    const fl = h('ul', 'sh-files');
    Array.from(files).sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).forEach(([f, n]) => {
      const li = h('li', null);
      li.dataset.key = f;  // kept by its file (patch, heals-page.js), not by its place in the list
      li.append(h('code', 'sh-at', f), h('span', 'sh-files-n', plural(n, 'entry', 'entries')));
      fl.append(li);
    });
    if (!files.size) fl.append(h('li', 'sh-none', 'No entry is kept.'));
    const how = h('div', 'sh-how'), hl = h('ul', null);
    (docs ? ['Each entry is done when the docs match what the code does. The card changes no code.',
      'The card checks each entry against main first. Its reply names an entry that is already fixed or no longer true.']
      : ['Each entry is done when its Proof no longer holds. The card checks each entry against main first. Its reply names an entry that is already fixed or no longer true.',
        'The fix of a self-heals entry adds one check, in a test that is already there when one covers the behavior.',
        'For an already guarded entry, the card checks that its guard still stops the outcome. If the guard no longer does, the card fixes it as harm, with one check.'])
      .forEach((s) => hl.append(h('li', null, s)));
    how.append(h('p', 'sh-label', 'How this card is reviewed'), hl);
    card.append(h('h4', 'sh-detail-title', 'The card'), lt, lp, dl, h('p', 'sh-label', 'Files it touches'), fl, how,
      h('p', 'sh-hint', docs ? 'When the card lands, its entries leave the docs list as fixed. If you shut it before it lands, they come back on the docs list.'
        : 'When the card lands, its entries leave the list as fixed. If you shut it before it lands, they come back on the list, and their days start again.'));
    return card;
  }
  // Summary of earlier waves that succeeded before a later wave failed or got no answer; empty when none succeeded.
  function priorLine(filedCount, filedWaves, totalWaves, priorSaid) {
    if (!filedWaves) return '';
    const cards = Array.isArray(priorSaid) && priorSaid.length ? `: ${priorSaid.join('; ')}` : '';
    return `Filed ${plural(filedCount, 'entry', 'entries')} in ${filedWaves} of ${totalWaves} waves${cards}.`;
  }
  // Apply the final result of runWaves() for sheet v: hand unanswered waves to afterNoAnswer, report partial or first-
  // wave failures via ACT_FEEDBACK (keeping earlier waves' filed lines on both sh.note and S.note), or close the sheet
  // before ctrl.ok() so the shared toast displays the result after the sheet closes.
  function finishFiling(v, out, ctrl, allRefs) {
    const { sh } = v, ctx = S.ctx;
    const prior = priorLine(out.filedItems.length, out.filedWaves, out.total, out.said);
    if (out.status === 'no-answer') {
      if (prior) S.note = prior;
      afterNoAnswer({ ...v, kept: out.pendingWave, prior, laterCount: out.laterItems.length, waveNum: out.waveIndex + 1, totalWaves: out.total, ctrl, allRefs });
      return;
    }
    S.busy = false;
    if (out.status === 'failed') {
      sh.fbKept = keptOf(sheetModel(S.m));
      const msg = prior
        ? `${prior} Wave ${out.waveIndex + 1} failed: ${out.error}. ${plural(out.remainingItems.length, 'unfiled entry remains', 'unfiled entries remain')} kept.`
        : out.total > 1 ? `Not filed (wave 1 of ${out.total}): ${out.error}` : `Not filed: ${out.error}`;
      if (S.sheet === sh) { sh.note = prior || ''; if (prior) S.note = prior; }
      else if (prior) S.note = msg;
      ctrl?.fail({ reason: out.error || msg, failedKeys: out.failedWave.map((r) => r.e.id), refs: allRefs });
      ctx.redraw();
      return;
    }
    const detail = out.said.join('; ');
    const allCount = v.trackedCount || out.filedItems.length;
    sh.filedRows = [];
    if (S.sheet === sh) leave(sh.fbKey);
    S.note = out.total > 1 ? `Filed (${out.total} waves): ${detail}` : `Filed: ${detail}`;
    ctx.redraw();
    ctrl?.ok({ count: allCount, refs: allRefs, note: detail, doneText: `${plural(allCount, 'entry', 'entries')} filed` });
  }
  // POST /control heals <batch | docs> <area | -> <--held | --queue> --prio P<n> --title <title> <the ids kept>. Kept
  // sets above healsMax.batch (400) partition by primary file into sequential <= 400-ID waves (partitionWaves,
  // runWaves, waveTitle, parts/heals-cards.js), advancing ACT_FEEDBACK by entry count across waves. Single multi-item
  // requests pass realCountOnly so snapshot marks update the count when available and an unnumbered ring shows otherwise.
  function fileSheet(held, retryIds = null) {
    const v = sheetModel(S.m), { sh } = v, ctx = S.ctx, cards = cardsOf();
    const af = window.ACT_FEEDBACK, retrySet = Array.isArray(retryIds) && retryIds.length ? new Set(retryIds.map(String)) : null;
    const target = retrySet ? v.kept.filter((r) => retrySet.has(r.e.id)) : v.kept;
    if (S.busy || !target.length || !titleSaid(v)) return;
    const waves = cards.partitionWaves(target), customTitle = sh.title, mode = held ? '--held' : '--queue';
    const fbKey = sheetFbKey(sh, held), focus = held ? 'sheet-held' : 'sheet-queue';
    const multiWave = waves.length > 1;
    if (!retrySet) sh.filedRows = [];
    const trackedRows = retrySet ? sh.filedRows.concat(target.filter((r) => !sh.filedRows.some((x) => x.key === r.key))) : target.slice();
    sh.fbKey = fbKey;
    sh.fbKept = keptOf(v);
    sh.note = '';
    const sub = document.documentElement?.dataset?.ctSub || (sh.list === 'docs' ? 'docs' : 'areas');
    const ctrl = af ? af.start({
      key: fbKey, focus, repo: sh.repo, multiRepo: true, page: 'Self-heals', dest: 'selfheals', sub,
      retry: Boolean(retrySet), running: 'Filing', done: (n) => `${plural(n, 'entry', 'entries')} filed`,
      items: trackedRows.map((r) => r.e.id), itemNoun: ['entry', 'entries'], hasRows: true, realCountOnly: !multiWave,
      readItem: (id) => liveSheetRef(sh, id),
      poll: !multiWave ? () => window.CT_OVERLAYS?.refreshHeals?.(sh.repo) : null,
      onDraw: () => { if (S.sheet === sh) drawSheet(); },
      onRetry: (keys) => fileSheet(held, keys),
    }) : null;
    if (af && !ctrl) return;
    S.busy = true;
    const allRefs = {}, waveSaid = new Map();
    let filedSoFar = retrySet ? Math.max(0, trackedRows.length - target.length) : 0;
    const sendWave = (waveRows, i, total) => {
      const title = cards.waveTitle({
        docs: v.docs, areaName: v.areaName, customTitle,
        waveIndex: i, totalWaves: total, waveCount: waveRows.length,
      });
      const args = [sh.list, sh.area || '-', mode, '--prio', sh.prio, '--title', title, ...waveRows.map((r) => r.e.id)];
      return ctx.post('control', { action: 'heals', args, repo: sh.repo })
        .then((res) => (res.status === 502 || res.status === 504 ? { noAnswer: true }
          : res.text().then((t) => {
            const saidText = String(t).trim() || `the build machine answered ${res.status}`;
            if (res.ok) waveSaid.set(i, saidText);
            return { ok: res.ok, said: saidText };
          })))
        .catch(() => ({ noAnswer: true }));
    };
    cards.runWaves(waves, sendWave, {
      onProgress: () => { if (S.sheet === sh) drawSheet(); },
      onWaveOk: (waveRows, i, total) => {
        const doneKeys = waveRows.map((r) => r.key);
        doneKeys.forEach((k) => S.checked.delete(k));
        if (typeof onFiled === 'function') onFiled(sh.list, doneKeys);
        const ref = cards.parseCardRef(waveSaid.get(i) || '');
        waveRows.forEach((r) => {
          allRefs[r.e.id] = { ref };
          if (!sh.filedRows.some((x) => x.key === r.key)) sh.filedRows.push(r);
        });
        filedSoFar += waveRows.length;
        if (multiWave) ctrl?.progress({ completed: filedSoFar, refs: allRefs });
        if (i + 1 < total) {
          const next = cards.retainUnfiled(sh.keys, sh.keep, doneKeys);
          sh.keys = next.keys; sh.keep = next.keep; sh.count = null;
          sh.fbKept = keptOf(sheetModel(S.m));
          remember(sh);
        }
      },
    }).then((out) => finishFiling({ ...v, kept: target, trackedCount: trackedRows.length }, out, ctrl, allRefs));
  }
  // The sheet's list of its project in a GET part?tab=heals answer (the Self-heals list as the Board holds it now, the
  // read askOne in parts/app-tabs.js does): ids, the ids on it, held, each id a batch card holds with that card (its
  // batched; and each id the dropped record holds as fixed by a batch card's end, with that card: healsbatchgone(),
  // lib/healsrejudge.sh, moves there the entries of a batch card that ended, so a card that landed before this read
  // still counts; dropped.batch must be a non-empty string or finite number (as healsbatchgone() writes), so a
  // healsfixed() drop — whether batch false or missing batch from an older build machine — is not counted as a filing), and readAt, when the project's snapshot the list is of began (null: not given); else null when the
  // answer is not that shape or has no such list. Data only: no page.
  function listNow(x, sh) {
    const p = x && x.panels && x.panels.declined, ls = p && !p.error && p.data && p.data.heals;
    const mine = Array.isArray(ls) ? ls.find((l) => l && typeof l === 'object' && l.repo === sh.repo) : null;
    const one = mine ? (sh.list === 'docs' ? mine.docs : mine) : null, es = one && one.entries, b = one && one.batched;
    if (!Array.isArray(es) || !b || typeof b !== 'object' || Array.isArray(b)) return null;
    const held = new Map(Object.entries(b));
    const idOk = (v) => (typeof v === 'string' && v !== '') || (typeof v === 'number' && Number.isFinite(v));
    (Array.isArray(mine.dropped) ? mine.dropped : []).forEach((e) => {
      const d = e && typeof e === 'object' ? e.dropped : null, c = d && typeof d === 'object' ? d.filed : null, batch = d && typeof d === 'object' ? d.batch : null;
      if (d && d.why === 'fixed' && idOk(batch) && idOk(c) && typeof e.id === 'string' && !held.has(e.id)) held.set(e.id, c);
    });
    return { ids: new Set(es.filter((e) => e && typeof e === 'object').map((e) => e.id)), held,
      readAt: typeof mine.readAt === 'string' ? mine.readAt : null };
  }
  // A filing with no answer judged from plain data: keptIds, the ids of the sheet's kept entries, and now, listNow()'s
  // list read again. gone: the kept ids no longer on the list; filed: those of gone that a card holds (now.held);
  // cards: how many cards hold them; still: how many kept ids are still on the list.
  function judgeFiling(keptIds, now) {
    const gone = keptIds.filter((id) => !now.ids.has(id)), filed = gone.filter((id) => now.held.has(id));
    return { gone, filed, cards: new Set(filed.map((id) => String(now.held.get(id)))).size, still: keptIds.length - gone.length };
  }
  // How long the sheet waits for a snapshot begun after the filing got no answer: a read every NEW_WAIT ms, NEW_TRIES
  // times, then the result is not known.
  const NEW_WAIT = 10000, NEW_TRIES = 12;
  const NOT_KNOWN = 'The build machine did not answer, and the list could not be read again after the filing: it is not known whether the entries were filed. Open the Self-heals list again to see which entries are still on it.';
  // The filing of the kept entries of v got no answer, so it is not known whether it ran. The list is read again, and
  // judged (judgeList) only from a list whose snapshot (its readAt) the build machine began at or after the Board's
  // first answer to that read (X-Answered-At, as POST /control's): an older one can predate the filing's marks. Not the
  // answer's updatedAt: a --publish stamps the snapshot it keeps with its own time. Until one comes, the read is sent
  // again. A read that fails, or no such snapshot in time: the result is not known. A list not of the shape: judged.
  function afterNoAnswer(v) {
    const { sh } = v, ctx = S.ctx, prior = v.prior || '';
    const wavePrefix = v.totalWaves > 1 ? `Wave ${v.waveNum} of ${v.totalWaves}: ` : '';
    const say = (t, refs = v.allRefs) => {
      const msg = prior ? `${prior} ${t}` : t;
      if (S.sheet === sh) {
        if (v.ctrl) { sh.note = ''; v.ctrl.lost({ refs, msg }); }
        else sh.note = msg;
      } else {
        S.note = msg;
        if (v.ctrl) v.ctrl.lost({ refs, msg });
      }
    };
    say(wavePrefix ? `${wavePrefix}the build machine did not answer. Reading the list again to see what was filed…`
      : 'The build machine did not answer. Reading the list again to see what was filed…');
    ctx.redraw();
    const unknown = () => { S.busy = false; say(`${wavePrefix}${NOT_KNOWN}`); ctx.redraw(); };
    let mark = null, tries = 0;
    const read = () => (typeof window.fetch === 'function' ? window.fetch(`part?repo=${encodeURIComponent(sh.repo)}&tab=heals`) : Promise.reject(new Error('no fetch')))
      .then((r) => {
        if (!r.ok || r.status === 202) return null;
        const at = Number(r.headers && typeof r.headers.get === 'function' ? r.headers.get('X-Answered-At') : NaN);
        return r.json().then((x) => x.refreshError ? null : { x, at });
      })
      .catch(() => null)
      .then((a) => {
        if (!a || (mark === null && !(Number.isFinite(a.at) && a.at > 0))) { unknown(); return; }
        if (mark === null) mark = a.at * 1000;
        const now = listNow(a.x, sh), t = now && now.readAt !== null ? ctx.parse(now.readAt) : null;
        if (now === null || (t !== null && t >= mark)) { judgeList(v, a.x, say, wavePrefix); return; }
        tries += 1;
        if (tries > NEW_TRIES) { unknown(); return; }
        say(wavePrefix ? `${wavePrefix}the build machine did not answer. Waiting for the next read of the list to see what was filed…`
          : 'The build machine did not answer. Waiting for the next read of the list to see what was filed…');
        ctx.redraw();
        window.setTimeout(read, NEW_WAIT);
      });
    read();
  }
  // The list read again (x, from a snapshot begun after the filing got no answer), for the kept entries of v: one a
  // batch card holds now, or that a batch card that ended took to the dropped record, was filed (in that card: now.held,
  // listNow()); one still on the list is not marked filed (its GitHub issue can still exist, below). All filed: as a
  // filing that answered. Some: the sheet keeps the others. None left: not known whether a GitHub issue was made. No such list: not known.
  // An entry still on the list can be one whose GitHub issue the build machine made before it stopped, not yet marked
  // (healsbatchone(), conveyor/lib/heals.sh): the note says to look for that issue (lookFirst) both when none left
  // and when some did, so the note does not say that those were not filed. It sends the owner to GitHub for every
  // project: healsbatchone() files with gh, whatever the project's issue tracker.
  const lookFirst = (of, obj, repo) => ` It can still have made ${window.DASH_TRACKER.typeOf(repo) === 'github' ? 'a GitHub issue' : 'an issue'} for ${of} before it stopped: look for that issue on GitHub before you file ${obj}again.`;
  function partialJudgeNote(m, filedLen, k, other, cards, wavePrefix, unsent, repo) {
    const inCards = filedLen ? ` The filed ones are in ${cards}.` : '';
    const left = other ? ` ${plural(other, 'other entry', 'other entries')} left the list, but no batch card holds ${other === 1 ? 'it' : 'them'}.` : '';
    const look = k ? lookFirst(k === 1 ? 'the entry still on the list' : 'the entries still on the list', k === 1 ? 'it ' : 'them ', repo) : '';
    return `${wavePrefix}${filedLen} of ${m} entries were filed; ${k} ${k === 1 ? 'is' : 'are'} still on the list.${inCards}${left} The build machine did not answer, so the list was read again.${look}${unsent}`;
  }
  function judgeList(v, x, say, wavePrefix = '') {
    const { sh } = v, ctx = S.ctx, m = v.kept.length, now = listNow(x, sh), prior = v.prior || '';
    S.busy = false;
    if (now === null) { say(`${wavePrefix}${NOT_KNOWN}`); ctx.redraw(); return; }
    const j = judgeFiling(v.kept.map((r) => r.e.id), now), gone = v.kept.filter((r) => j.gone.includes(r.e.id)), filed = j.filed, k = j.still;
    const unsent = v.laterCount > 0 ? ` ${plural(v.laterCount, 'remaining entry was', 'remaining entries were')} not sent yet.` : '';
    if (!gone.length) { say(`${wavePrefix ? `${wavePrefix}the` : 'The'} build machine did not answer, and the ${plural(m, 'kept entry is', 'kept entries are')} still on the list.${lookFirst(m === 1 ? 'it' : 'them', '', sh.repo)}${unsent}`); ctx.redraw(); return; }
    const cards = plural(j.cards, 'card', 'cards'), goneKeys = gone.map((r) => r.key);
    gone.forEach((r) => { S.gone.add(r.key); S.checked.delete(r.key); sh.keep.delete(r.key); });
    if (typeof onFiled === 'function') onFiled(sh.list, goneKeys);
    sh.keys = sh.keys.filter((key) => !goneKeys.includes(key));
    if (filed.length < m) {
      sh.count = null;
      sh.fbKept = keptOf(sheetModel(S.m));
      const mergedRefs = { ...(v.allRefs || {}) };
      filed.forEach((id) => { const raw = now.held.get(id); mergedRefs[id] = { ref: typeof raw === 'number' || /^[1-9][0-9]*$/.test(String(raw)) ? `#${raw}` : String(raw) }; });
      say(partialJudgeNote(m, filed.length, k, gone.length - filed.length, cards, wavePrefix, unsent, sh.repo), mergedRefs);
      remember(sh); ctx.redraw(); return;
    }
    const confirmed = `the build machine did not answer, but the list was read again: the ${plural(m, 'kept entry', 'kept entries')} left it, filed in ${cards}.`;
    const mergedRefs = { ...(v.allRefs || {}) };
    filed.forEach((id) => { const raw = now.held.get(id); mergedRefs[id] = { ref: typeof raw === 'number' || /^[1-9][0-9]*$/.test(String(raw)) ? `#${raw}` : String(raw) }; });
    if (v.laterCount > 0) {
      sh.count = null;
      sh.fbKept = keptOf(sheetModel(S.m));
      say(`${wavePrefix}${confirmed}${unsent}`, mergedRefs);
      if (S.sheet === sh) S.note = `${prior ? `${prior} ` : ''}${wavePrefix}${plural(m, 'entry', 'entries')} filed in ${cards}.`;
      remember(sh); ctx.redraw(); return;
    }
    const allCount = v.trackedCount || filed.length;
    sh.filedRows = [];
    if (S.sheet === sh) leave(sh.fbKey);
    S.note = prior ? `${prior} ${wavePrefix}${confirmed}` : `Filed: ${confirmed}`;
    ctx.redraw();
    v.ctrl?.ok({ count: allCount, refs: mergedRefs, note: S.note, doneText: `${plural(allCount, 'entry', 'entries')} filed` });
  }
  window.DASH_APP.part('heals-sheet', (shared) => {
    ({ S, h, patch, areaOf, plural, said, pTag, kindPill, notesOf, daysLeft, fixOf, NOT_READ, areaRows, byLeft, holdScroll, liveCtl, onFiled } = shared);
    // inPlace: the sheet takes the page's place (index.html).
    // listNow and judgeFiling: data only, for dashboard-logic.heals-sheet.test.mjs.
    return { drawSheet, open, sync, inPlace: () => !OV(), listNow, judgeFiling };
  });
})();
