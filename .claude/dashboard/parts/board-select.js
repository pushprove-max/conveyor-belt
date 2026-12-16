// SPDX-License-Identifier: Apache-2.0
// Select on the Queue page: a box on each row of Held and Queue, and a bar that does one action for each selected issue.
// Part of panels/board.js, which asks for it by name (DASH_APP.use) and gives it what it uses; boot.js loads it
// before the panels. Select (the head of Held and of Queue) turns Select on for both lists: each issue's row, and
// each row of a card with no GitHub issue, gets a box (role="checkbox") in place of its own buttons (card() of
// parts/board-cards.js, the rows of parts/board-filters.js and parts/board-followups.js, the pinned card ids of
// panels/board.js), and keeps its own lines; a press on the row
// checks or clears it. Each group heading has "Select all <n>": the group's rows in view. Done ends Select and clears
// the selection. While one row or more is checked, a bar at the foot shows the count, Start now, Release hold, Hold,
// Depends on…, Close issue (on a second press, within ARM_MS) and Clear. Each action but Close issue sends, for each
// selected row in turn, what the row's own button sends (send(), the one POST control); Close issue, which no row has,
// sends the server's close-issue for each selected issue: an action that does not apply to a row skips it. The panel's line then says what was done, what
// was skipped and why, and what failed with the build machine's reason. The rows done leave the selection; the
// others stay. The selection is kept by project and issue (or card id) through each draw, and a row that left the
// lists leaves it. At most MAX rows.
(() => {
  'use strict';
  // What this part uses of panels/board.js, set when board.js asks for the part (DASH_APP.part, at the end). later:
  // the Board's shared names, read when called: rows (parts/board-rows.js), unshaped and heldCardsOf
  // (parts/board-filters.js), startable, movesOf, depend and depNumbers (parts/board-cards.js), followups and
  // pinIds (parts/board-followups.js) and guarded (parts/board-push.js) are of other parts.
  let S, num, issues, kinds, waitsOf, waitsOnly, button, say, draw, send, elOf, PART, DEPENDS_MAX, later;
  const MAX = 50;
  // on: Select is on; keys: the selected rows (keyOf); running: projects with a bar action out; dep: the bar's Depends
  // on… field is open, with its text; heard: the page's press listener is set (selDrawn). Close issue's armed state is
  // the Board's own (S.armed, set by guarded(): bar()).
  const B = { on: false, keys: new Set(), running: new Set(), dep: false, depText: '', heard: false };
  const running = () => (S.d ? B.running.has(S.d.repo) : B.running.size > 0);
  // How long the first press of Close issue waits for the second.
  const ARM_MS = 6000;
  // A row's key: the project and its issue number, or its card id for a card with no GitHub issue.
  const keyOf = (x) => `${S.d.repo}:${typeof x.card === 'string' && x.card && num(x.issue) === null ? x.card : x.issue}`;
  // The key a row is drawn with while Select is on, else null (the row draws its own buttons).
  const selKey = (x) => (B.on && S.d && x ? keyOf(x) : null);
  // The box of row el (key: selKey), named for a reader: none when Select is off.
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
  // "Clear these <n>" when each of them is checked. None when Select is off or the group has no row with a box.
  function selAll(sum, rows) {
    const ks = Array.from(rows).map((r) => r.dataset && r.dataset.sel).filter(Boolean);
    if (!B.on || !ks.length) return;
    const all = ks.every((k) => B.keys.has(k)), b = S.ctx.h('button', 'btn btn-quiet sel-all', `${all ? 'Clear these' : 'Select all'} ${ks.length}`);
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
  // Select all of the group det: its rows drawn; all of them cleared when each is checked.
  function flipAll(det) {
    const ks = Array.from(det.querySelectorAll('[data-sel]')).map((r) => r.dataset.sel);
    if (ks.every((k) => B.keys.has(k))) ks.forEach((k) => B.keys.delete(k));
    else ks.forEach((k) => { if (B.keys.size < MAX) B.keys.add(k); });
    draw();
  }
  // Select and Done: Done ends Select and clears the selection. Each row of the lists is drawn anew: rows() would keep
  // its node with the handlers of its first draw (a card's drag and arrow keys, set only when drawn with Select off).
  function toggle() {
    B.on = !B.on; B.keys.clear(); B.dep = false; B.depText = '';
    const el = elOf(PART);
    if (el) el.querySelectorAll('.board-col li.bcard, .board-col li.row, .board-col li.board-pin').forEach((r) => r.remove());
    draw();
  }
  const headButton = (key) => button('Select', 'btn-quiet board-sel', `select-${key}`, 'Select issues to act on together', toggle);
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
  const VERB = { now: 'Started', release: 'Released', hold: 'Held', depends: 'Set Depends on for', 'close-issue': 'Closed' };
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
  function run(what, ns = []) {
    if (S.busy || running()) { say('Wait: the build machine did not answer the last change yet.'); return Promise.resolve(false); }
    const { m: all } = listed(), repo = S.d.repo, repoUrl = S.d.repoUrl, done = [], skipped = [], failed = [];
    B.running.add(repo);
    const one = (k) => {
      const r = all.get(k);
      // An issue while GitHub did not list the issues: nothing says what it is now.
      if (!r) { skipped.push([nameOfKey(k), 'GitHub did not list it']); return Promise.resolve(); }
      const why = skipOf(what, r, ns);
      if (why) { skipped.push([nameOf(r), why]); return Promise.resolve(); }
      return Promise.resolve(go(what, r, ns, repo)).then((ok) => {
        if (ok) { done.push(nameOf(r)); B.keys.delete(k); return; }
        // send() said why on the panel's line: the build machine's reason.
        // A line about another project kept on screen (say) is not this one's reason.
        const said = S.said && S.said.repo === repo && typeof S.said.text === 'string' ? S.said.text.replace(/^Not done: /, '') : 'not done';
        failed.push([nameOf(r), said]);
      });
    };
    return Array.from(B.keys).reduce((p, k) => p.then(() => one(k)), Promise.resolve()).then(() => {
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
  // Close issue is the Board's two-press button (guarded(), parts/board-push.js), with its key and a wait of ARM_MS:
  // the first press arms it, the second sends the server's close-issue for each selected issue.
  const CLOSE = 'sel-close';
  // The armed state holds only while no other input comes: each key pressed (a shortcut, Tab, Escape: any keydown),
  // each press of a pointer (pointerdown, of any button: a right press before its menu opens, a middle press), a click
  // and a menu key (contextmenu) end it, but a new main-button press, Enter or Space of Close issue itself. In the
  // capture phase, so it sees a press that a part stops (a row's box, a link, a shortcut). Enter held down on Close
  // issue repeats its keydown, and each one would press the button: a repeat is stopped, so a second press is a new one.
  function otherPress(e) {
    const key = e.type === 'keydown', onIt = !!(e.target && e.target.closest && e.target.closest(`[data-act="${CLOSE}"]`));
    const press = onIt && (key ? e.key === 'Enter' || e.key === ' ' : e.type !== 'contextmenu' && !e.button);
    if (press && key && e.repeat) { e.preventDefault(); e.stopPropagation(); return; }
    if (press || S.armed !== CLOSE) return;
    S.armed = false; draw();
  }
  // The selected rows that are GitHub issues: the ones Close issue can close.
  const issueKeys = () => Array.from(B.keys).filter((k) => /^#/.test(nameOfKey(k))).length;
  // The bar at the foot: the count, the actions and Clear; the Depends on… field when open; the limit at MAX.
  function bar() {
    const h = S.ctx.h, n = B.keys.size, bar = h('div', 'board-selbar'), off = S.busy || running();
    bar.setAttribute('role', 'toolbar'); bar.setAttribute('aria-label', 'Act on the selected issues');
    // Each button has a class of its own (its key): a part drawn again is found by its tag and class (ctx.renew).
    const act = (text, cls, key, fn) => { const b = button(text, `${cls} ${key}`, key, `${text} for the ${plural(n)} selected`, fn); b.disabled = off; return b; };
    const dep = act('Depends on…', 'btn-quiet', 'sel-depends', () => { B.dep = !B.dep; draw(); });
    dep.setAttribute('aria-expanded', String(B.dep));
    // Close issue, a button that cannot be undone ('final'). Armed, guarded() gives it the ask as its words and label,
    // aria-pressed and data-armed (the page then does not reload for a new version: app-feed.js busy()).
    const issuesIn = issueKeys(), close = later.guarded(CLOSE, 'final', 'Close issue', `Click again to close ${plural(issuesIn)}`,
      CLOSE, `Close issue for the ${plural(n)} selected`, () => run('close-issue'), ARM_MS);
    close.classList.add(CLOSE);
    close.disabled = off || !issuesIn;
    bar.append(h('span', 'sel-count', `${n} selected`), act('Start now', 'btn-primary', 'sel-now', () => run('now')),
      act('Release hold', 'btn-quiet', 'sel-release', () => run('release')), act('Hold', 'btn-quiet', 'sel-hold', () => run('hold')), dep, close,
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
  // A press on a row with a box checks or clears it, and Select all checks its group: by the Board's own node, as a
  // row drawn again keeps its node (rows()) with the handlers of its first draw.
  function listen(board) {
    board.addEventListener('click', (e) => {
      if (!B.on || !e.target.closest) return;
      const all = e.target.closest('[data-act="select-all"]');
      if (all) { e.preventDefault(); flipAll(all.closest('details')); return; }
      const row = e.target.closest('[data-sel]');
      if (!row) return;
      e.preventDefault(); flip(row.dataset.sel);
    });
    board.addEventListener('keydown', (e) => {
      const box = B.on && e.target.closest ? e.target.closest('.sel-box') : null;
      if (!box || (e.key !== ' ' && e.key !== 'Enter')) return;
      e.preventDefault(); e.stopPropagation(); flip(box.closest('[data-sel]').dataset.sel);
    });
  }
  // Each draw of the Board panel el (cards()): the rows that left the lists leave the selection, the heads' Select
  // reads Done while Select is on, and the bar shows while a row is checked.
  function selDrawn(el) {
    const board = el.querySelector('.board'), { m, whole } = listed(), mine = `${S.d.repo}:`;
    if (!board.selHeard) { board.selHeard = true; listen(board); }  // not a data-sel attribute: that marks a row
    // Once a page: a press anywhere on it (the bar is outside .board) ends an armed Close issue.
    if (!B.heard) { B.heard = true; ['pointerdown', 'click', 'contextmenu', 'keydown'].forEach((t) => document.addEventListener(t, otherPress, true)); }
    // Another project's rows, and each row no list has now: an issue only while GitHub listed the issues.
    Array.from(B.keys).forEach((k) => { if (!k.startsWith(mine) || (!m.has(k) && (whole || !/^#/.test(nameOfKey(k))))) B.keys.delete(k); });
    el.querySelectorAll('.board-head > .board-sel').forEach((b) => {
      S.ctx.setText(b, B.on ? 'Done' : 'Select');
      b.classList.toggle('btn-primary', B.on); b.classList.toggle('btn-quiet', !B.on);
      b.setAttribute('aria-pressed', String(B.on));
    });
    // The bar's box is the sticky part (ct-shell.css), in the panel after the lists: it stays at the foot of the screen
    // while the panel is in view. The bar on its own would stick only inside its box, which is as tall as the bar.
    let box = el.querySelector(':scope > .board-selbox');
    if (!box) { box = S.ctx.h('div', 'board-selbox'); board.after(box); }
    later.rows(box, B.on && B.keys.size ? [bar()] : []);
  }
  window.DASH_APP.part('board-select', function (shared) {
    ({ S, num, issues, kinds, waitsOf, waitsOnly, button, say, draw, send, elOf, PART, DEPENDS_MAX } = shared);
    later = shared;
    return { selKey, selBox, selAll, headButton, selDrawn };
  });
})();
