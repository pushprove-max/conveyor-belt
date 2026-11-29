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
  // A control, and a part that holds one, is put in as its new copy when it changed: its handlers read the snapshot
  // it was drawn from, and the parts beside it in its copy. A box of rows (NEST: a section, a list, a table, a group,
  // a row) holds controls in its rows, and is put in place a level down; so a rule's row keeps its label's node, and
  // its controls (.rules-ctl) come anew when they changed. A part of the user's (the fold of the other models, with
  // its search) is a control too, unless the panel names it a box of rows (the Tests page's folds: how.nest).
  const CONTROLS = 'a[href], button, input, textarea, select, label, details, summary';
  const NEST = ['section, nav, ul, ol, li, table, thead, tbody, tr, .rules-top, .rules-indexed, .rules-pick, .rules-sets',
    '.rules-row, .rules-stats, .rules-price-seats, [data-price-group], .pre-two, .pre-listbox, .pre-tools, .pre-tscroll'].join(', ');
  const whole = (n) => !n.matches(how.nest) && (n.matches(CONTROLS) || !!n.querySelector(CONTROLS));
  // A control drawn the same is kept, unless the panel names the controls it keeps (how.stay: those whose handlers
  // read only the page and the panel's state, or are their onclick or onchange, which the kept node takes from its new
  // copy: handlers). Then such a control, and a part that holds only such controls, is kept and shows its new copy, its
  // markup the same or not; every other control, and each part that holds one, is put in as its new copy at each draw.
  const stays = (n) => !how.stay || [n, ...n.querySelectorAll(CONTROLS)].every((x) => !x.matches(CONTROLS) || x.matches(how.stay));
  const anew = (o, f) => o.tagName !== f.tagName || (whole(f) && (how.stay ? !stays(f) : o.outerHTML !== f.outerHTML));
  const RULES = { ids: IDS, nest: NEST, stay: null };
  // A kept control's handler set as a property (onclick, onchange) is its new copy's: it reads the new snapshot.
  const ON = ['onclick', 'onchange'];
  function handlers(n, f) { ON.forEach((k) => { if (n[k] !== f[k]) n[k] = f[k]; }); }
  // The key of each node under box, as place() reads them on the next draw; a box of rows is marked as filled.
  function stamp(box) {
    const cs = Array.from(box.children), keys = keyed(cs);
    cs.forEach((c) => { c.dataset.key = keys.get(c); if (c.children.length) { c.dataset.filled = '1'; stamp(c); } });
    return box;
  }
  // A field's value, check and part check (indeterminate) are not in its markup: a kept field n (and each under it)
  // takes its new copy's, which the draw set from the record, the draft or the text typed. Each kept control under it
  // takes its new copy's handlers.
  const FIELDS = 'input, select, textarea';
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
  // A part with text of its own beside its parts (a hint with a code span) shows f node by node: a text has its new
  // words, a part kept is put in place, another part is put in its place, and the nodes over f's count are taken out.
  function inline(n, f) {
    const xs = Array.from(f.childNodes);
    xs.forEach((x, i) => {
      const y = n.childNodes[i];
      if (!y) n.append(x);
      else if (y.nodeType === 3 && x.nodeType === 3) { if (y.data !== x.data) y.data = x.data; }
      else if (y.nodeType === 1 && x.nodeType === 1 && !anew(y, x)) put(y, x);
      else y.replaceWith(x);
    });
    while (n.childNodes.length > xs.length) n.lastChild.remove();
  }
  const said = (n) => Array.from(n.childNodes).some((c) => c.nodeType === 3 && c.textContent.trim());
  // The kept node n shows its new copy f: its attributes, then its text or its parts (each kept part shows its own
  // copy, and a part put in carries its own value), then its value and handlers when it is a field or a control. A
  // node drawn the same takes the values of the fields under it and the handlers of the controls, node for node.
  function put(n, f) {
    if (n === f) return;
    if (n.outerHTML === f.outerHTML && stays(f)) { values(n, f); return; }
    Array.from(n.attributes).forEach(({ name }) => { if (!f.hasAttribute(name)) n.removeAttribute(name); });
    Array.from(f.attributes).forEach(({ name, value }) => ctx.setAttr(n, name, value));
    if (n.matches(CONTROLS)) handlers(n, f);
    // Read before its parts move: a select whose options are put in n has no value of its own.
    const own = n.matches(FIELDS) ? { value: f.value, checked: f.checked, indeterminate: f.indeterminate } : null;
    if (!f.children.length) ctx.setText(n, f.textContent);
    else if (said(f) || said(n) || !n.children.length) inline(n, f);
    else place(n, Array.from(f.children));
    if (own) field(n, own);
  }
  // The rows fresh (new nodes, stamped) in box, in that order. A part that holds a control and changed, or whose tag
  // changed, is put in as its new copy before the rows are put in place (list keeps the node it finds).
  function place(box, fresh) {
    // The panel's own line (.rules-note), which a draw put among its rows (Presets puts it above its list), stays
    // where it is when the new copy leaves it out: its text and its Undo are its own.
    const note = Array.from(box.children).find((n) => n.matches('.rules-note'));
    if (note && !fresh.some((f) => f.matches('.rules-note'))) fresh.splice(Array.from(box.children).indexOf(note), 0, note);
    const keys = keyed(fresh), old = new Map(Array.from(box.children, (n) => [n.dataset.key, n]));
    fresh.forEach((f) => {
      const o = old.get(keys.get(f));
      if (o && o !== f && anew(o, f)) o.replaceWith(f);
    });
    ctx.list(box, fresh, (n) => keys.get(n), (f) => f, put).forEach((n) => n.classList.remove('enter'));
  }
  // A panel's sections (parts), made anew by its draw, in its box (.rules) with the panel's ctx (at): its long texts as
  // parts and its controls off while a change is out (lock) before they are compared, so that a part drawn the same
  // equals its copy. how: the panel's ids (keyOf), boxes of rows (NEST) and kept controls (stays); the Rules' by default.
  function placed(box, parts, lock, at, way = RULES) {
    ctx = at; how = way;
    const fresh = ctx.h('div', 'rules');
    fresh.append(...parts);
    lock(fresh);
    place(box, Array.from(stamp(fresh).children));
  }
  window.DASH_APP.part('rules-place', () => ({ placed }));
})();
