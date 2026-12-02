// SPDX-License-Identifier: Apache-2.0
// The Rules part's panels drawn in place (#1937, part 3 of #1930). Part of panels/rules.js, which asks for it by name
// (DASH_APP.use); boot.js loads it before the panels. Each draw makes a panel's sections anew, and placed() puts them
// in the place they go: a row with the key of a row there keeps that node and shows what its new copy shows, a row
// that came is added, and a row whose key left is taken out. So at a refresh the tab does not flash, and the focus,
// a scroll place and an open list stay. The Tests page's panels (#1938, parts/tests-rows.js) are put in place by it
// too, with their own ids, boxes and kept controls (placed's how).
(() => {
  'use strict';
  let ctx, how;  // the panel's ctx and its way of placing (ids, nest, stay), for the draw in progress (placed)
  // A row's key: the id its data gives it (a rule, a group of rules, an issue, a preset, a model, a seat, a figure, an
  // action), else its tag and class. Rows of one box with the same key are told apart by their place among them (keyed).
  const IDS = ['rule', 'set', 'issue', 'group', 'preset', 'model', 'seat', 'figure', 'act'];
  function keyOf(n) {
    const id = how.ids.find((k) => n.dataset[k] !== undefined);
    return id ? `${n.tagName}:${id}:${n.dataset[id]}` : `${n.tagName}.${n.className}`;
  }
  function keyed(nodes) {
    const seen = new Map();
    return new Map(nodes.map((n) => { const k = keyOf(n), i = seen.get(k) || 0; seen.set(k, i + 1); return [n, i ? `${k}#${i}` : k]; }));
  }
  // A control, and a part that holds one, is put in as its new copy at each draw, even when it is drawn the same: its
  // handlers read the snapshot it was drawn from, and the parts beside it in its copy, so a kept one would act on an
  // old snapshot or change a copy off the page. The focus and the caret go to the new copy (swap); the field the user
  // is in, drawn the same, stays and acts as its new copy (keep). A box of rows (NEST:
  // a section, a list, a table, a group, a row, the Presets list's cards and each card, the preset picked or the editor (it scrolls in its place on a wide screen), the Split large issues limits' grid, the Rules tab's view bar, its two sides and its summary strip: parts/rules-studio.js) holds controls in its rows, and is put in place a level down; so a
  // rule's row keeps its label's node, and its controls (.rules-ctl) come anew. A fold (the other models) is a box of
  // rows too, as are the Lanes rule's controls and its lanes: a refresh keeps the fold, its rows and each lane, with
  // their new text. A handler on a kept box reads the page (S, e.currentTarget), never a node of its own draw. A panel
  // names its own boxes of rows (how.nest: the Tests page's folds).
  const CONTROLS = 'a[href], button, input, textarea, select, label, summary';
  const NEST = ['section, nav, ul, ol, li, table, thead, tbody, tr, details, .rules-top, .rules-indexed, .rules-pick, .rules-sets',
    '.rules-row, .rules-split-grid, .rules-stats, .rules-price-seats, [data-price-group], .pre-two, .pre-listbox, .pre-tools, .pre-tscroll, .pre-cards, .pre-card, .pre-detail',
    '.rules-row[data-rule="lanes"] > .rules-ctl, .lanes, .lanes-grid, .lanes-lane', '.rules-subnav, .rules-subnav-views, .rules-subnav-side, .rules-summary'].join(', ');
  const whole = (n) => !n.matches(how.nest) && (n.matches(CONTROLS) || !!n.querySelector(CONTROLS));
  // A panel may name the controls it keeps (how.stay: those whose handlers read only the page and the panel's state,
  // or are their onclick or onchange, which the kept node takes from its new copy: handlers). Then such a control, and
  // a part that holds only such controls, is kept and shows its new copy, its markup the same or not; every other
  // control, and each part that holds one, is put in as its new copy at each draw.
  const stays = (n) => !how.stay || [n, ...n.querySelectorAll(CONTROLS)].every((x) => !x.matches(CONTROLS) || x.matches(how.stay));
  const anew = (o, f) => o.tagName !== f.tagName || (whole(f) && !(how.stay && stays(f)));
  const RULES = { ids: IDS, nest: NEST, stay: null };
  // A kept control's handler set as a property (onclick, onchange) is its new copy's: it reads the new snapshot.
  const ON = ['onclick', 'onchange'];
  function handlers(n, f) { ON.forEach((k) => { if (n[k] !== f[k]) n[k] = f[k]; }); }
  // A handler of a kept box that reads the snapshot (a lane's press and drop): on() keeps it on the node, and a kept
  // node takes its new copy's (carry), so it acts on the new snapshot, not on the one it was drawn from. Such a
  // handler reads the node it is on as e.currentTarget, as the node it was made on may be its detached copy.
  function on(n, type, fn) {
    if (!n.ons) n.ons = {};
    if (!(type in n.ons)) n.addEventListener(type, (e) => { const go = n.ons[type]; if (go) go(e); });
    n.ons[type] = fn;
  }
  function carry(n, f) {
    if (!n.ons && !f.ons) return;
    const ons = f.ons || {};
    Object.keys(n.ons || {}).forEach((t) => { if (!(t in ons)) n.ons[t] = null; });
    Object.entries(ons).forEach(([t, fn]) => on(n, t, fn));
  }
  // The key of each node under box, as place() reads them on the next draw; a box of rows is marked as filled.
  function stamp(box) {
    const cs = Array.from(box.children), keys = keyed(cs);
    cs.forEach((c) => { c.dataset.key = keys.get(c); if (c.children.length) { c.dataset.filled = '1'; stamp(c); } });
    return box;
  }
  // A field's value, check and part check (indeterminate) are not in its markup: a kept field n (and each under it)
  // takes its new copy's, which the draw set from the record, the draft or the text typed. Each kept control under it
  // takes its new copy's handlers.
  const FIELDS = 'input, select, textarea', AS = ['value', 'checked', 'selectedIndex', 'disabled'];
  function field(x, y) {
    if (x.value !== y.value) x.value = y.value;
    if (x.checked !== y.checked) x.checked = y.checked;
    if (x.indeterminate !== y.indeterminate) x.indeterminate = y.indeterminate;
  }
  function values(n, f) {
    const of = (x, sel) => [x, ...x.querySelectorAll(sel)].filter((y) => y.matches(sel));
    const fs = of(f, FIELDS), cs = of(f, CONTROLS);
    of(n, FIELDS).forEach((x, i) => { if (fs[i]) field(x, fs[i]); });
    of(n, CONTROLS).forEach((x, i) => { if (cs[i]) handlers(x, cs[i]); });
  }
  // The field the user is in (FIELDS, with the focus) stays the node it is when its new copy is drawn the same: put in
  // as its copy, an open list of a select closes, and a key typed in a field can be lost. It takes its copy's value
  // and handlers (heard: those the draw gave it), and its copy, which those handlers and the parts beside it in its draw
  // read and set, reads and sets it (AS): so it acts on the snapshot now, as a control put in as its new copy does.
  function heard(make) {
    const T = window.EventTarget.prototype, add = T.addEventListener;
    T.addEventListener = function (type, fn, o) {
      if (this instanceof window.Element && this.matches(FIELDS)) (this.heard = this.heard || []).push([type, fn, o]);
      return add.call(this, type, fn, o);
    };
    try { return make(); } finally { T.addEventListener = add; }
  }
  function keep(n, f) {
    field(n, f);
    handlers(n, f);
    (n.heard || []).forEach(([type, fn, o]) => n.removeEventListener(type, fn, o));
    n.heard = f.heard || [];
    n.heard.forEach(([type, fn, o]) => n.addEventListener(type, fn, o));
    AS.forEach((k) => Object.defineProperty(f, k, { configurable: true, get: () => n[k], set: (v) => { n[k] = v; } }));
    Object.defineProperty(f, 'closest', { configurable: true, value: (sel) => n.closest(sel) });
  }
  // The nodes from o down to the node a in it, each with the node of f that has its key (stamp) and its tag: null
  // when one has none, or when a's is not drawn the same.
  function twin(o, f, a) {
    const path = [];
    for (let x = a; x !== o; x = x.parentNode) path.unshift(x);
    const pairs = [[o, f]];
    for (const x of path) {
      const b = Array.from(pairs[pairs.length - 1][1].children).find((c) => c.dataset.key === x.dataset.key);
      if (!b || b.tagName !== x.tagName) return null;
      pairs.push([x, b]);
    }
    return pairs[pairs.length - 1][1].outerHTML === a.outerHTML ? pairs : null;
  }
  // o shows its copy f, down to the field kept (pairs: each node kept with its copy): each node kept stays on the
  // page, and the parts of its copy are put in around it.
  function graft(pairs) {
    pairs.forEach(([o, f], i) => {
      if (i === pairs.length - 1) { keep(o, f); return; }
      const k = pairs[i + 1][0], fs = Array.from(f.childNodes), at = fs.indexOf(pairs[i + 1][1]);
      attrs(o, f);
      Array.from(o.childNodes).forEach((y) => { if (y !== k) y.remove(); });
      k.before(...fs.slice(0, at));
      k.after(...fs.slice(at + 1));
    });
  }
  // The part o on the page is put out for its new copy f, but for the field the user is in, kept when it is drawn the
  // same (graft). Else the node that had the focus in o (by its place in o) gives it to its copy, with the caret and
  // the text picked in a field: a refresh while the user types goes on unseen. It gives the node now on the page.
  function swap(o, f) {
    const a = document.activeElement, all = (n) => [n, ...n.querySelectorAll('*')];
    const pairs = a && o.contains(a) && a.matches(FIELDS) ? twin(o, f, a) : null;
    if (pairs) { graft(pairs); return o; }
    const at = a && o.contains(a) ? all(o).indexOf(a) : -1;
    o.replaceWith(f);
    if (at < 0) return f;
    const b = all(f)[at];
    if (!b || b.tagName !== a.tagName || b.disabled) return f;
    b.focus({ preventScroll: true });
    if (typeof a.selectionStart === 'number' && typeof b.selectionStart === 'number') b.setSelectionRange(a.selectionStart, a.selectionEnd, a.selectionDirection);
    return f;
  }
  // A part with text of its own beside its parts (a hint with a code span) shows f node by node: a text has its new
  // words, a part with no control is put in place, another part is put in its place, and the nodes over f's count are
  // taken out.
  function inline(n, f) {
    const xs = Array.from(f.childNodes);
    xs.forEach((x, i) => {
      const y = n.childNodes[i];
      if (!y) n.append(x);
      else if (y.nodeType === 3 && x.nodeType === 3) { if (y.data !== x.data) y.data = x.data; }
      else if (y.nodeType === 1 && x.nodeType === 1 && !anew(y, x)) put(y, x);
      else if (y.nodeType === 1 && x.nodeType === 1) swap(y, x);
      else y.replaceWith(x);
    });
    while (n.childNodes.length > xs.length) n.lastChild.remove();
  }
  const said = (n) => Array.from(n.childNodes).some((c) => c.nodeType === 3 && c.textContent.trim());
  // The kept node n (a box of rows, a part with no control, or a control the panel keeps) shows its new copy f: its
  // handlers (carry), its attributes, then its text or its parts (each kept part shows its own copy, each other control
  // comes anew), then its value and handlers when it is a field or a control. A part drawn the same with no control
  // under it, or with only controls the panel keeps, takes the values of the fields under it and the handlers of the
  // controls, node for node.
  function attrs(n, f) {
    Array.from(n.attributes).forEach(({ name }) => { if (!f.hasAttribute(name)) n.removeAttribute(name); });
    Array.from(f.attributes).forEach(({ name, value }) => ctx.setAttr(n, name, value));
  }
  function put(n, f) {
    if (n === f) return;
    carry(n, f);
    if (n.outerHTML === f.outerHTML && (how.stay ? stays(f) : !f.querySelector(CONTROLS))) { values(n, f); return; }
    attrs(n, f);
    if (n.matches(CONTROLS)) handlers(n, f);
    // Read before its parts move: a select whose options are put in n has no value of its own.
    const own = n.matches(FIELDS) ? { value: f.value, checked: f.checked, indeterminate: f.indeterminate } : null;
    if (!f.children.length) ctx.setText(n, f.textContent);
    else if (said(f) || said(n) || !n.children.length) inline(n, f);
    else place(n, Array.from(f.children));
    if (own) field(n, own);
  }
  // The rows fresh (new nodes, stamped) in box, in that order. A part that holds a control, or whose tag changed, is
  // put in as its new copy before the rows are put in place (list keeps the node it finds).
  function place(box, fresh) {
    // The panel's own line (.rules-note), which a draw put among its rows (Presets puts it above its list), stays
    // where it is when the new copy leaves it out: its text and its Undo are its own.
    const note = Array.from(box.children).find((n) => n.matches('.rules-note'));
    if (note && !fresh.some((f) => f.matches('.rules-note'))) fresh.splice(Array.from(box.children).indexOf(note), 0, note);
    const keys = keyed(fresh), old = new Map(Array.from(box.children, (n) => [n.dataset.key, n]));
    // A part kept round the field in use (graft) already shows its copy: it is listed as itself.
    fresh.forEach((f, i) => {
      const o = old.get(keys.get(f));
      if (o && o !== f && anew(o, f) && swap(o, f) === o) { keys.set(o, keys.get(f)); fresh[i] = o; }
    });
    ctx.list(box, fresh, (n) => keys.get(n), (f) => f, put).forEach((n) => n.classList.remove('enter'));
  }
  // A panel's sections, made anew by its draw (make), in its box (.rules) with the panel's ctx (at): its long texts as
  // parts and its controls off while a change is out (lock) before they are compared, so that a part drawn the same
  // equals its copy. how: the panel's ids (keyOf), boxes of rows (NEST) and kept controls (stays); the Rules' by default.
  function placed(box, make, lock, at, way = RULES) {
    ctx = at; how = way;
    const fresh = ctx.h('div', 'rules');
    fresh.append(...heard(make));
    lock(fresh);
    place(box, Array.from(stamp(fresh).children));
  }
  window.DASH_APP.part('rules-place', () => ({ placed, on }));
})();
