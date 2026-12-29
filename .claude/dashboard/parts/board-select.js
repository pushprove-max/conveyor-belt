// SPDX-License-Identifier: Apache-2.0
// Select on the Queue page: an always-on checkbox on each actionable row of Held and Queue, and a sticky bar that does
// one action for each selected issue. Part of panels/board.js, which asks for it by name (DASH_APP.use) and gives it
// what it uses; boot.js loads it before the panels. Each issue's row, and each row of a card with no GitHub issue, has a
// checkbox (role="checkbox") beside its own lines (card() of parts/board-cards.js, the rows of parts/board-filters.js
// and parts/board-followups.js, the pinned card ids of panels/board.js). Pressing the checkbox checks or clears the row;
// pressing a GitHub issue row body opens the Issue Inspector (cards with no GitHub issue and pinned card rows do not). Each group heading (and Up Next) has "Select all <n>": the group's
// rows in view. While one row or more is checked, a sticky bar at the foot shows the count, Start now, Queue,
// Hold, Depends on…, Close issue and Clear. Start now and Close issue need two presses. Each action but Close issue sends, for
// each selected row in turn, what the row's own button sends (send(), the one POST control); Close issue, which no row
// has, sends the server's close-issue for each selected issue: an action that does not apply to a row skips it. The
// panel's line then says what was done, what was skipped and why, and what failed with the build machine's reason. The
// rows done leave the selection; the others stay. The selection is kept by project and issue (or card id) through each
// draw, and a row that left the lists leaves it. At most MAX rows.
(() => {
  'use strict';
  // What this part uses of panels/board.js, set when board.js asks for the part (DASH_APP.part, at the end). later:
  // the Board's shared names, read when called: rows (parts/board-rows.js), unshaped and heldCardsOf
  // (parts/board-filters.js), startable, movesOf, depend and depNumbers (parts/board-cards.js), followups and
  // pinIds (parts/board-followups.js) and guarded (parts/board-push.js) are of other parts.
  let S, num, issues, kinds, waitsOf, waitsOnly, button, say, draw, send, DEPENDS_MAX, later;
  const MAX = 50;
  // keys: the selected rows (keyOf); running: projects with a bar action out; dep: the bar's Depends on… field is open,
  // with its text; heard: the page's press listener is set (selDrawn). Start now and Close issue use the Board's own state
  // (S.armed, set by guarded(): bar()).
  const B = { keys: new Set(), running: new Set(), dep: false, depText: '', heard: false };
  const running = () => (S.d ? B.running.has(S.d.repo) : B.running.size > 0);
  // How long Start now and Close issue wait for the second press.
  const ARM_MS = 6000;
  // A row's key: the project and its issue number, or its card id for a card with no GitHub issue.
  const keyOf = (x) => `${S.d.repo}:${typeof x.card === 'string' && x.card && num(x.issue) === null ? x.card : x.issue}`;
  // The key a row is drawn with (always on when a project and row exist).
  const selKey = (x) => (S.d && x ? keyOf(x) : null);
  // The checkbox of row el (key: selKey), named for a reader.
  function selBox(el, key, name) {
    if (!key) return [];
    const on = B.keys.has(key), box = S.ctx.h('span', 'sel-box');
    el.dataset.sel = key;
    el.classList.toggle('sel-on', on);
    box.setAttribute('role', 'checkbox'); box.setAttribute('aria-checked', String(on)); box.setAttribute('aria-label', `Select ${name}`);
    box.tabIndex = 0; box.dataset.act = 'select-row';
    return [box];
  }
  // "Select all <n>" in a group's heading (sum), before its count: n is the group's rows drawn (in view). It reads
  // "Clear these <n>" when each of them is checked. Updated in place or removed when the group has no row with a box.
  function selAll(sum, rows) {
    const ks = Array.from(rows).map((r) => r.dataset && r.dataset.sel).filter(Boolean);
    const old = sum.querySelector ? sum.querySelector(':scope > .sel-all') : null;
    if (!ks.length) { if (old) old.remove(); return; }
    const all = ks.every((k) => B.keys.has(k)), label = `${all ? 'Clear these' : 'Select all'} ${ks.length}`;
    if (old) { S.ctx.setText(old, label); return; }
    const b = S.ctx.h('button', 'btn btn-quiet sel-all', label);
    b.type = 'button'; b.dataset.act = 'select-all';
    sum.insertBefore(b, sum.querySelector(':scope > .panel-count'));
  }
  // The rows of the lists, by key (m): the issues of Held and Queue (unshaped: every issue, the filter's hidden ones
  // too), the held cards with no GitHub issue, the queued and held follow-up cards and cards to build next, and the
  // pinned card ids of queued cards (pinIds(true): the filter's hidden ones too). whole: false while GitHub did not
  // list the issues: no issue is known then, so none left the lists; the cards with no GitHub issue are known all the same.
  function listed() {
    const raw = later.unshaped(), m = new Map(), card = (x, col) => m.set(keyOf(x), { x, col, card: true });
    ['held', 'queue'].forEach((col) => issues(raw[col]).forEach((x) => { if (x && num(x.issue) !== null) m.set(keyOf(x), { x, col, card: false }); }));
    const f = later.followups();
    later.heldCardsOf().all.concat(issues(f.soon), issues(f.held)).forEach((x) => {
      if (x && typeof x.card === 'string' && x.card) card(x, x.held === true ? 'held' : 'queue');
    });
    later.pinIds(true).filter((id) => !m.has(keyOf({ card: id }))).forEach((id) => {
      const x = issues(S.d.cards).find((c) => c && c.card === id);
      card(x || { card: id }, x && x.held === true ? 'held' : 'queue');
    });
    return { m, whole: raw.held !== null && raw.queue !== null };
  }
  const nameOf = (r) => (r.card ? r.x.card : `#${r.x.issue}`);
  // The name of a selected row by its key alone (no list has it now): its issue as #N, else its card id.
  const nameOfKey = (k) => { const id = k.slice(k.indexOf(':') + 1); return /^[0-9]+$/.test(id) ? `#${id}` : id; };
  function flip(key) {
    if (B.keys.has(key)) B.keys.delete(key);
    else if (B.keys.size < MAX) B.keys.add(key);
    draw();
  }
  // Select all of the group box (<details> or section.board-col): its rows drawn; cleared when each is checked.
  // For section.board-col (Up Next), scope to its direct .board-cards list so follow-up groups are not swept in.
  function flipAll(box) {
    if (!box) return;
    const sel = box.matches && box.matches('.board-col') ? ':scope > .board-cards > [data-sel]' : '[data-sel]';
    const ks = Array.from(box.querySelectorAll(sel)).map((r) => r.dataset.sel);
    if (!ks.length) return;
    if (ks.every((k) => B.keys.has(k))) ks.forEach((k) => B.keys.delete(k));
    else ks.forEach((k) => { if (B.keys.size < MAX) B.keys.add(k); });
    draw();
  }
  // Why action what does not apply to row r, or null: as the row's own buttons show (startable, movesOf).
  function skipOf(what, r, ns) {
    const x = r.x;
    if (what === 'now') return later.startable(x) ? null : waitsOf(x).length && x.forced !== true ? 'waits on another issue' : 'not built itself';
    if (what === 'release') {
      if (r.card ? x.held === true : later.movesOf(x, r.col).mine) return null;
      if (r.card || r.col !== 'held') return 'not held';
      if (kinds(x).includes('split')) return 'Split into parts';
      return kinds(x).includes('you') ? 'not built itself' : 'not held by you';
    }
    if (what === 'hold') return (r.card ? x.held !== true : r.col === 'queue' || waitsOnly(x)) ? null : 'already held';
    // Depends on… and Close issue (ns is empty): a card with no GitHub issue has no issue to write to or to close.
    if (r.card) return 'no GitHub issue';
    return ns.includes(x.issue) ? 'cannot depend on itself' : null;
  }
  // The row's own action for row r (close-issue, which no row has: the server's Close issue), by send(), to project repo (the one the bar was pressed in, whatever project is
  // picked while the batch is out): its answer, true when done.
  function go(what, r, ns, repo) {
    const id = String(r.card ? r.x.card : r.x.issue);
    if (what === 'depends') return later.depend(r.x, 'add', ns, repo);
    if (what === 'release') return send('release', [id], () => { if (!r.card && waitsOf(r.x).length) S.released.add(r.x.issue); }, repo);
    return send(what, [id], null, repo);
  }
  const VERB = { now: 'Started', release: 'Released', hold: 'Held', retry: 'Retried', depends: 'Set Depends on for', 'close-issue': 'Closed' };
  const plural = (n) => `${n} ${n === 1 ? 'issue' : 'issues'}`;
  // The line that says what the action did in project repo (repoUrl: its address): the rows done, the rows skipped by
  // reason, and each failure with its reason, drawn by the Board's text part (a code span in it as code, a file
  // linked in repo). The project's tag leads it when another project is on screen now.
  function result(what, done, skipped, failed, repo, repoUrl) {
    const h = S.ctx.h, line = h('span', 'board-selresult'), T = window.DASH_APP.text;
    if (repo !== S.d.repo) line.append(S.ctx.tag(repo));
    if (done.length) line.append(S.ctx.chip(`✓ ${VERB[what]} ${plural(done.length)}`, 'ok'), `: ${done.join(', ')}.`);
    else line.append(S.ctx.chip('Nothing done', 'quiet'));
    if (skipped.length) {
      const by = new Map();
      skipped.forEach(([n, why]) => by.set(why, (by.get(why) || []).concat([n])));
      line.append(` Skipped ${skipped.length}: ${Array.from(by, ([why, ns]) => `${why} (${ns.join(', ')})`).join('; ')}.`);
    }
    failed.forEach(([n, why]) => line.append(` Not done for ${n}: `, T.fill(h('span', 'board-selwhy'), why, repoUrl, new Set(T.pathsIn(why)), 'why')));
    return line;
  }
  // The action what for each selected row, one after the other, to the project on screen at the press. Only one change
  // is out at a time for a project (send()): the bar waits while another is out for the project on screen.
  function run(what, ns = [], targets) {
    if (S.busy || running()) { say(window.DASH_APP.waitLine.text); return Promise.resolve(false); }
    const all = targets || listed().m, selection = targets ? parts.picked : B.keys;
    const repo = S.d.repo, repoUrl = S.d.repoUrl, done = [], skipped = [], failed = [];
    B.running.add(repo);
    const one = (k) => {
      const r = all.get(k);
      // An issue while GitHub did not list the issues: nothing says what it is now.
      if (!r) { skipped.push([nameOfKey(k), 'GitHub did not list it']); return Promise.resolve(); }
      const why = skipOf(what, r, ns);
      if (why) { skipped.push([nameOf(r), why]); return Promise.resolve(); }
      return Promise.resolve(go(what, r, ns, repo)).then((ok) => {
        if (ok) { done.push(nameOf(r)); selection.delete(k); return; }
        // send() said why on the panel's line: the build machine's reason.
        // A line about another project kept on screen (say) is not this one's reason.
        const said = S.said && S.said.repo === repo && typeof S.said.text === 'string' ? S.said.text.replace(/^Not done: /, '') : 'not done';
        failed.push([nameOf(r), said]);
      });
    };
    return Array.from(targets ? targets.keys() : selection).reduce((p, k) => p.then(() => one(k)), Promise.resolve()).then(() => {
      B.running.delete(repo);
      if (what === 'depends' && done.length && S.d && repo === S.d.repo) { B.dep = false; B.depText = ''; }
      say(result(what, done, skipped, failed, repo, repoUrl), null, undefined, repo);
      draw();
      return true;
    }, (e) => { B.running.delete(repo); draw(); throw e; });
  }
  // Depends on…: the issue numbers typed, for each selected issue.
  function addDeps() {
    const ns = later.depNumbers(B.depText);
    if (!ns.length) { say('Type the number of an open issue they depend on.'); return; }
    if (ns.length > DEPENDS_MAX) { say(`At most ${DEPENDS_MAX} issues at once.`); return; }
    run('depends', ns);
  }
  const NOW = 'sel-now', CLOSE = 'sel-close';
  // The armed state holds only while no other input comes: each key pressed (a shortcut, Tab, Escape: any keydown),
  // each press of a pointer (pointerdown, of any button: a right press before its menu opens, a middle press), a click
  // and a menu key (contextmenu) end it, except a new main-button press, Enter or Space on the same button.
  // Capture sees presses that a part stops. Holding Enter must not count as a second press.
  function otherPress(e) {
    if (S.armed !== NOW && S.armed !== CLOSE) return;
    const key = e.type === 'keydown', onIt = e.target.closest?.(`[data-act="${S.armed}"]`);
    const press = onIt && (key ? e.key === 'Enter' || e.key === ' ' : e.type !== 'contextmenu' && !e.button);
    if (press && key && e.repeat) { e.preventDefault(); e.stopPropagation(); return; }
    if (press) return;
    S.armed = false; draw();
  }
  // The selected rows that are GitHub issues: the ones Close issue can close.
  const issueKeys = () => Array.from(B.keys).filter((k) => /^#/.test(nameOfKey(k))).length;
  // The bar at the foot: the count, the actions and Clear; the Depends on… field when open; the limit at MAX.
  function bar(m) {
    const h = S.ctx.h, n = B.keys.size, bar = h('div', 'board-selbar'), off = S.busy || running();
    bar.setAttribute('role', 'toolbar'); bar.setAttribute('aria-label', 'Act on the selected issues');
    // Each button has a class of its own (its key): a part drawn again is found by its tag and class (ctx.renew).
    const act = (text, cls, key, fn) => { const b = button(text, `${cls} ${key}`, key, `${text} for the ${plural(n)} selected`, fn); b.disabled = off; return b; };
    const dep = act('Depends on…', 'btn-quiet', 'sel-depends', () => { B.dep = !B.dep; draw(); });
    dep.setAttribute('aria-expanded', String(B.dep));
    const starts = Array.from(B.keys).filter((k) => m.has(k) && later.startable(m.get(k).x)).length;
    const now = later.guarded(NOW, 'spend', 'Start now', `Click again to start ${plural(starts)}`,
      NOW, `Start now for the ${plural(n)} selected`, () => run('now'), ARM_MS);
    now.classList.add(NOW, 'btn-primary');
    now.disabled = off;
    // Close issue, a button that cannot be undone ('final'). Armed, guarded() gives it the ask as its words and label,
    // aria-pressed and data-armed (the page then does not reload for a new version: app-feed.js busy()).
    const issuesIn = issueKeys(), close = later.guarded(CLOSE, 'final', 'Close issue', `Click again to close ${plural(issuesIn)}`,
      CLOSE, `Close issue for the ${plural(n)} selected`, () => run('close-issue'), ARM_MS);
    close.classList.add(CLOSE);
    close.disabled = off || !issuesIn;
    bar.append(h('span', 'sel-count', `${n} selected`), now,
      act('Queue', 'btn-quiet', 'sel-release', () => run('release')), act('Hold', 'btn-quiet', 'sel-hold', () => run('hold')), dep, close,
      act('Clear', 'btn-quiet', 'sel-clear', () => { B.keys.clear(); B.dep = false; draw(); }));
    if (n >= MAX) bar.append(h('p', 'sel-max', `${MAX} is the most in one selection`));
    if (B.dep) {
      const f = h('input', 'field'), box = h('div', 'sel-deps');
      f.type = 'text'; f.dataset.act = 'sel-dep-input'; f.placeholder = 'Issue numbers: 7, 9'; f.value = B.depText;
      f.setAttribute('aria-label', 'Open issues the selected issues depend on');
      f.addEventListener('input', () => { B.depText = f.value; });
      f.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); addDeps(); } });
      box.append(f, act('Add', 'btn-quiet', 'sel-dep-add', addDeps));
      bar.append(box);
    }
    return bar;
  }
  // A press on a row's checkbox checks or clears it (leaving GitHub issue row body clicks for the Issue Inspector), and Select all
  // checks its group: delegated on .board so rows kept by rows() keep working across refreshes.
  function listen(board) {
    board.addEventListener('click', (e) => {
      if (!e.target || !e.target.closest) return;
      if (e.target.closest('[data-act="list-more"], [data-act="list-all"]')) selectionTools(board);
      const all = e.target.closest('[data-act="select-all"]');
      if (all) { e.preventDefault(); e.stopPropagation(); flipAll(all.closest('details, .board-col')); return; }
      const box = e.target.closest('.sel-box');
      if (!box) return;
      const row = box.closest('[data-sel]');
      if (!row) return;
      e.preventDefault(); e.stopPropagation(); flip(row.dataset.sel);
    });
    board.addEventListener('keydown', (e) => {
      const box = e.target && e.target.closest ? e.target.closest('.sel-box') : null;
      if (!box || (e.key !== ' ' && e.key !== 'Enter')) return;
      e.preventDefault(); e.stopPropagation(); flip(box.closest('[data-sel]').dataset.sel);
    });
  }
  const parts = { picked: new Set(), search: '', state: '' };
  function partPick(ref) {
    const k = `${S.d.repo}:${ref}`, pick = S.ctx.h('input');
    pick.type = 'checkbox';
    pick.dataset.act = 'pick-part';
    pick.dataset.repo = S.d.repo;
    pick.setAttribute('aria-label', `Select ${ref}`);
    // renew compares markup, so include the check in the markup as well.
    pick.defaultChecked = parts.picked.has(k);
    pick.addEventListener('change', () => {
      if (pick.checked) parts.picked.add(k); else parts.picked.delete(k);
      draw();
    });
    return pick;
  }
  function partTools(box, groups) {
    const h = S.ctx.h, tools = h('div', 'umbrella-tools'), filters = h('div', 'rules-held-tools');
    const search = h('input', 'field rules-search'), state = h('select', 'field');
    search.type = 'search';
    search.placeholder = 'Search umbrellas';
    search.dataset.act = 'umbrella-search';
    search.setAttribute('aria-label', search.placeholder);
    search.value = parts.search;
    search.addEventListener('input', () => { parts.search = search.value; draw(); });
    state.dataset.act = 'umbrella-state';
    state.setAttribute('aria-label', 'Filter umbrellas by state');
    for (const [value, label] of [['', `All (${groups.length})`], ['blocked', 'Has blocked'], ['open', 'Not closed']]) {
      const option = h('option', null, label);
      option.value = value;
      option.selected = parts.state === value;
      state.append(option);
    }
    state.addEventListener('change', () => { parts.state = state.value; draw(); });
    filters.append(search, state);
    const visible = new Set(), all = new Map(), q = parts.search.trim().toLowerCase();
    for (const { det, u, children } of groups) {
      det.hidden = !`#${u.issue} ${u.title || ''}`.toLowerCase().includes(q)
        || (parts.state === 'blocked' && !children.some((p) => p.state === 'blocked'))
        || (parts.state === 'open' && !u.notClosed);
      children.forEach((p) => {
        const k = `${S.d.repo}:${p.ref}`;
        all.set(k, p);
        if (!det.hidden) visible.add(k);
      });
    }
    for (const k of parts.picked) if (!all.has(k)) parts.picked.delete(k);
    const bar = window.DASH_APP.use('verify-ui', S.ctx).selToolbarEl([...visible], parts.picked, (next) => {
      parts.picked.clear();
      next.forEach((k) => parts.picked.add(k));
      draw();
    });
    bar.dataset.targets = JSON.stringify([...visible]);
    tools.append(filters, bar);
    if (!visible.size) tools.append(h('p', 'board-empty', groups.length ? 'No matching parts.' : 'No open umbrellas.'));
    box.prepend(tools);
    if (!parts.picked.size) return;
    const dock = h('div', 'board-selbar umbrella-dock');
    dock.append(h('span', 'sel-count', `${parts.picked.size} selected`));
    for (const what of ['release', 'retry']) {
      const targets = new Map();
      for (const k of parts.picked) {
        const p = all.get(k);
        if (!p.card || num(p.card.issue) === null) continue;
        if (what === 'retry' ? p.state === 'blocked' : later.movesOf(p.card, p.col).mine) {
          targets.set(k, { x: p.card, col: p.col });
        }
      }
      const n = targets.size, ids = [...targets.keys()].join(',');
      const act = () => run(what, [], targets);
      const b = what === 'retry'
        ? later.guarded(`part-retry:${ids}`, 'spend', `Retry blocked (${n})`, `Click again to retry ${n}`, 'part-retry', null, act)
        : button(`Queue held parts (${n})`, 'btn-primary', 'part-release', null, act);
      b.disabled = !n || running() || S.busy;
      b.dataset.targets = ids;
      dock.append(b);
    }
    dock.append(button('Clear', 'btn-quiet sel-clear', 'part-clear', null, () => { parts.picked.clear(); draw(); }));
    box.append(dock);
  }
  function selectionTools(board) {
    const ids = [...new Set(Array.from(board.querySelectorAll('.board-col:not([hidden]) [data-sel]'), (r) => r.dataset.sel))];
    let box = board.parentElement.querySelector('.queue-tools');
    if (!box) {
      box = S.ctx.h('div', 'queue-tools');
      board.before(box);
    }
    const ui = window.DASH_APP.use('verify-ui', S.ctx);
    const tools = ui.selToolbarEl(ids, B.keys, (next) => {
      B.keys.clear();
      for (const k of next) {
        if (B.keys.size === MAX) break;
        B.keys.add(k);
      }
      if (!B.keys.size) B.dep = false;
      draw();
    });
    // Equal counts after a filter change can still mean different click targets.
    tools.dataset.targets = JSON.stringify(ids);
    const fresh = S.ctx.h('div');
    fresh.append(tools);
    S.ctx.renew(box, fresh);
  }
  // Each draw of the Board panel el (cards()): drop rows that left the lists, and show the sticky bulk bar while 1+
  // rows are checked.
  function selDrawn(el) {
    const board = el.querySelector('.board'), { m, whole } = listed(), mine = `${S.d.repo}:`;
    if (!board.selHeard) { board.selHeard = true; listen(board); }  // not a data-sel attribute: that marks a row
    // Listen on the page because the bar is outside .board.
    if (!B.heard) { B.heard = true; ['pointerdown', 'click', 'contextmenu', 'keydown'].forEach((t) => document.addEventListener(t, otherPress, true)); }
    // Another project's rows, and each row no list has now: an issue only while GitHub listed the issues.
    const before = B.keys.size;
    Array.from(B.keys).forEach((k) => { if (!k.startsWith(mine) || (!m.has(k) && (whole || !/^#/.test(nameOfKey(k))))) B.keys.delete(k); });
    if (S.armed === NOW && B.keys.size !== before) S.armed = false;
    selectionTools(board);
    // The bar's box is the sticky part (ct-board.css), in the panel after the lists: it stays at the foot of the screen
    // while the panel is in view. The bar on its own would stick only inside its box, which is as tall as the bar.
    let box = el.querySelector(':scope > .board-selbox');
    if (!box) { box = S.ctx.h('div', 'board-selbox'); board.after(box); }
    later.rows(box, B.keys.size ? [bar(m)] : []);
  }
  window.DASH_APP.part('board-select', function (shared) {
    ({ S, num, issues, kinds, waitsOf, waitsOnly, button, say, draw, send, DEPENDS_MAX } = shared);
    later = shared;
    return { selKey, selBox, selAll, selDrawn, partPick, partTools };
  });
})();
