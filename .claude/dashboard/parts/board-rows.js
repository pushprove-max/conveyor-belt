// SPDX-License-Identifier: Apache-2.0
// The Board's panels drawn in place (#1936, part 2 of #1930). Part of panels/board.js, which asks for it by name
// (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels. Each draw makes its rows anew, and
// rows() puts them in the place they go: a row with the key of a row there keeps that node and shows what its new
// copy shows, a row that came is added, and a row whose key left is taken out. So at a refresh the page does not
// flash, and an open fold, the focus and typed text stay.
(() => {
  'use strict';
  let S, issues, ctl, say, send;  // panels/board.js's state and what pinsBack uses, set when board.js asks for the part (DASH_APP.part, at the end)
  // A row that holds rows (a group, a parent, its head and its list of parts or cards, numbered or not, the push actions, each push
  // action with its landed cards and its last run, a check run with its lanes, the control bar and its buttons, a row
  // of count tiles) is put in place a level down; any other row shows its new copy's parts (ctx.renew). A row of count
  // tiles is one of them: renew keeps a part where it was, so a tile that turned dim (a new part) would put the next
  // tile of the old one's kind out of today's order.
  const NEST = ['details, summary, ul, ol, .board-push, .board-bar, .board-bar > .board-acts, .board-limits, .board-push > .board-ctl',
    '[data-push="merge"], .merge-head, .merge-actions, .board-push-list, .board-push-last, .failed-box, .failed-list, .board-checkrun, .board-checkrun > .board-ctl, .board-split, .fact-row',
    '.board-sort-group, .board-smart-chip',
    '.board-inspector-pane, .board-inspector, .board-insp-body, .board-insp-section, .board-insp-deps, .board-insp-acts'].join(', ');
  // A row's key: the id its data gives it (a card's issue or id, a part, a project, an action, a failed case or a check
  // run's lane by its name), else its tag and class. Rows of one box with the same key (two reasons a button cannot
  // work, two lanes of one name) are told apart by their place among them (keyed).
  const IDS = ['issue', 'card', 'built', 'part', 'repo', 'push', 'group', 'filter', 'act', 'figure', 'case', 'file', 'lane'];
  function keyOf(n) {
    const id = IDS.find((k) => n.dataset[k]);
    return id ? `${id}:${n.dataset[id]}` : `${n.tagName}.${n.className}`;
  }
  function keyed(nodes) {
    const seen = new Map();
    return new Map(nodes.map((n) => { const k = keyOf(n), i = seen.get(k) || 0; seen.set(k, i + 1); return [n, i ? `${k}#${i}` : k]; }));
  }
  // A row with text of its own beside its parts (an empty column's line, with a link or Clear; a check run's running
  // lanes). renew sets only the parts of a row, so its own text is put in place node by node (inline).
  const said = (n) => n.children.length > 0 && Array.from(n.childNodes).some((c) => c.nodeType === 3 && c.textContent.trim());
  // The attributes and classes of a kept row are its new copy's; its key, its glide (style) and the classes a draw
  // or a drag put on it after it was drawn (enter, dragging) stay. A card's data (item) goes with it.
  const OWN = new Set(['class', 'style', 'data-key', 'data-filled']), KEEP = ['enter', 'dragging'];
  function sync(n, f) {
    Array.from(n.attributes).forEach(({ name }) => { if (!OWN.has(name) && !f.hasAttribute(name)) n.removeAttribute(name); });
    Array.from(f.attributes).forEach(({ name, value }) => { if (!OWN.has(name)) S.ctx.setAttr(n, name, value); });
    const cls = [...f.classList, ...KEEP.filter((c) => n.classList.contains(c) && !f.classList.contains(c))].join(' ');
    if (n.className !== cls) n.className = cls;
    if (f.item !== undefined) n.item = f.item;
  }
  // A row new to the page: its parts marked for renew, and a row that holds rows keyed a level down.
  function made(f) {
    if (f.tagName === 'DETAILS') f.foldRepo = S.d?.repo;
    if (!f.matches(NEST) || said(f)) return S.ctx.marked(f);
    const cs = Array.from(f.children), keys = keyed(cs);
    cs.forEach((c) => { c.dataset.key = keys.get(c); made(c); });
    f.dataset.filled = '1';
    return f;
  }
  // The row n with text of its own shows f node by node: a text has its new words, a part of text alone (a link, a
  // time) keeps its node with its new attributes and text, another part that changed is put in its place, and the
  // nodes over f's count are taken out.
  function inline(n, f) {
    const xs = Array.from(f.childNodes);
    xs.forEach((x, i) => {
      const y = n.childNodes[i], el = x.nodeType === 1;
      if (!y) n.append(el ? S.ctx.marked(x) : x);
      else if (y.nodeType === 3 && x.nodeType === 3) { if (y.data !== x.data) y.data = x.data; }
      else if (el && y.nodeType === 1 && y.tagName === x.tagName && !y.children.length && !x.children.length) { sync(y, x); S.ctx.setText(y, x.textContent); }
      else if (!el || y.nodeType !== 1 || y.outerHTML !== x.outerHTML) y.replaceWith(el ? S.ctx.marked(x) : x);
    });
    while (n.childNodes.length > xs.length) n.lastChild.remove();
  }
  // A kept row n shows its new copy f.
  function put(n, f) {
    if (n === f) return;
    // A selection can redraw a Queue fold before its queued toggle updates the saved state.
    if (n.tagName === 'DETAILS') {
      if (n.foldRepo === S.d?.repo && n.matches('.board-parent, .board-group, .queue-group')) f.open = n.open;
      n.foldRepo = S.d?.repo;
    }
    sync(n, f);
    const own = said(n) || said(f);
    if (n.matches(NEST) && !own && (f.children.length || !f.textContent)) { rows(n, Array.from(f.children)); return; }
    const value = f.tagName === 'SELECT' ? f.value : null;
    if (!f.children.length) S.ctx.setText(n, f.textContent);
    else if (own) inline(n, f);
    else {
      // A row that was text alone now has parts: its text goes first.
      if (!n.children.length) S.ctx.setText(n, '');
      S.ctx.renew(n, f);
    }
    if (value !== null && n.value !== value) n.value = value;
  }
  // The rows fresh (new nodes, or a node already in box, such as the filter's text box) in box, in that order. A row
  // that came has the enter motion, never under reduced motion.
  function rows(box, fresh) {
    const keys = keyed(fresh), added = S.ctx.list(box, fresh, (n) => keys.get(n), made, put);
    if (!S.ctx.motion()) added.forEach((n) => n.classList.remove('enter'));
  }
  // The one node of its kind in box (was, or null) shows f in place, comes (f) or goes (f null).
  function one(box, was, f) {
    if (was && f) put(was, f);
    else { if (was) was.remove(); if (f) box.append(made(f)); }
  }
  // A panel's body (x) is its state (node: no project to steer) drawn anew only when it did not show that state with
  // these words yet. True when it was drawn.
  function drawnAs(x, node) {
    const was = x.firstElementChild;
    if (was && was.dataset.boardNone === '1' && was.textContent === node.textContent) return false;
    node.dataset.boardNone = '1';
    x.replaceChildren(node);
    return true;
  }
  // While a change is out the controls under root (sel) are off; once it is answered, the ones it turned off are on
  // again (a kept control is the node it was, so the next draw does not turn it on).
  function busyOff(root, sel) {
    root.querySelectorAll(sel).forEach((b) => {
      if (b.dataset && b.dataset.afPhase) return;
      if (S.busy) { if (!b.disabled) { b.disabled = true; b.dataset.busy = ''; } } else if (b.hasAttribute('data-busy')) { b.disabled = false; b.removeAttribute('data-busy'); }
    });
  }
  // Each card under el with its place (its column and its index among that column's cards), worked out in one pass
  // without per-card sibling scans. A card glides only when its place changed; one pushed down by the row that filters
  // or the counts growing above it does not.
  function places(el) {
    const seen = new Map();
    return Array.from(el.querySelectorAll('.bcard'), (c) => {
      const col = c.closest('.board-col');
      if (!col) return [c, ''];
      const i = seen.get(col) || 0;
      seen.set(col, i + 1);
      return [c, `${col.dataset.col}:${i}`];
    });
  }
  // The box and place of each card under el before a draw, by its key (none with no motion).
  function boxes(el, motion) {
    const before = new Map();
    if (motion) places(el).forEach(([c, place]) => before.set(keyOf(c), { box: c.getBoundingClientRect(), place }));
    return before;
  }
  // After the draw, a card whose place changed glides from its old box; a card that came is marked new (enter).
  // Every position read runs before any style or class write, then one layout barrier commits every start transform
  // before the transitions are set.
  let glideRun = 0;
  const glideTag = new WeakMap();
  function glide(el, before, enter) {
    if (!before.size && !enter) return;
    const entered = [], moved = [];
    places(el).forEach(([c, place]) => {
      const was = before.get(keyOf(c));
      if (!was) { if (enter) entered.push(c); return; }
      if (was.place === place) return;
      const a = was.box, b = c.getBoundingClientRect(), dx = a.left - b.left, dy = a.top - b.top;
      if (dx || dy) moved.push({ c, dx, dy });
    });
    entered.forEach((c) => c.classList.add('enter'));
    if (!moved.length) return;
    const run = ++glideRun;
    moved.forEach(({ c, dx, dy }) => {
      glideTag.set(c, run);
      c.style.transition = 'none';
      c.style.transform = `translate(${dx}px, ${dy}px)`;
    });
    void el.offsetWidth;  // one layout commits every start position before the glide is set
    const motionMs = window.DASH_APP.MOTION_MS;
    moved.forEach(({ c }) => {
      c.style.transition = `transform ${motionMs}ms cubic-bezier(.2,.7,.2,1)`;
      c.style.transform = '';
    });
    window.setTimeout(() => { moved.forEach(({ c }) => { if (glideTag.get(c) === run) c.style.transition = ''; }); }, motionMs + 20);
  }
  // The Undo of a change to the pins was that pinned or moved the pins moved (panels/board.js withPins and place),
  // worked out when it is clicked from the newest pins (DASH_APP.control.back), so a pin All open issues set since
  // stays. That order names the pins it was worked out from (--was): the host refuses it when they changed, as a pin
  // another tab set that this page has not seen yet would be dropped, and it says so on the line, which keeps the Undo. When none of the pins moved was pinned before the change, it only unpins them (50 at a time, as the host
  // takes them): when expected (the pins left by place()) is passed, each batch sends --was so a pin another tab
  // changed or moved since is kept, and the engine refuses an order with no issues. The newest pins are those of the project on screen, so an
  // Undo for another project (r) is refused, as Rules refuses it, and the line keeps its Undo for when r is picked.
  // The order names the pins it was worked out from (--was): the host refuses it when its record holds others, such
  // as a pin a tab at another address of the Board set, which this tab never hears of.
  function pinsBack(was, moved, r, expected) {
    if (r !== S.d.repo) { say(`Not done: that Undo is for ${r}; pick it to undo the change there.`, () => pinsBack(was, moved, r, expected)); return Promise.resolve(false); }
    const again = () => pinsBack(was, moved, r, expected);  // refused, the line keeps this Undo, to click once the newest pins show
    const now = issues((ctl() || {}).order).map(String);
    if (moved.some((n) => was.includes(n))) return send('order', ['--was', JSON.stringify(now)].concat(window.DASH_APP.control.back(was, moved, now)), null, r, null, again);
    let left = Array.isArray(expected) ? expected.map(String) : null;
    return moved.reduce((p, n, i) => (i % 50 ? p : p.then((ok) => {
      if (!ok) return false;
      const batch = moved.slice(i, i + 50);
      const args = left ? ['--was', JSON.stringify(left)].concat(batch) : batch;
      if (left) left = left.filter((x) => !batch.includes(x));
      return send('unpin', args, null, r, null, again);
    })), Promise.resolve(true));
  }
  window.DASH_APP.part('board-rows', function (shared) {
    ({ S, issues, ctl, say, send } = shared);
    return { rows, one, drawnAs, busyOff, boxes, glide, pinsBack };
  });
})();
