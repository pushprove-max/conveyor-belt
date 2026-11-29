// SPDX-License-Identifier: Apache-2.0
// The Rules part's panels drawn in place (#1937, part 3 of #1930). Part of panels/rules.js, which asks for it by name
// (DASH_APP.use); boot.js loads it before the panels. Each draw makes a panel's sections anew, and placed() puts them
// in the place they go: a row with the key of a row there keeps that node and shows what its new copy shows, a row
// that came is added, and a row whose key left is taken out. So at a refresh the tab does not flash, and the focus,
// a scroll place and an open list stay.
(() => {
  'use strict';
  let ctx;  // the panel's ctx, for the draw in progress (placed)
  // A row's key: the id its data gives it (a rule, a group of rules, an issue, a preset, a model, a seat, a figure, an
  // action), else its tag and class. Rows of one box with the same key are told apart by their place among them (keyed).
  const IDS = ['rule', 'set', 'issue', 'group', 'preset', 'model', 'seat', 'figure', 'act'];
  function keyOf(n) {
    const id = IDS.find((k) => n.dataset[k] !== undefined);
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
  // its search) is a control too.
  const CONTROLS = 'a[href], button, input, textarea, select, label, details, summary';
  const NEST = ['section, nav, ul, ol, li, table, thead, tbody, tr, .rules-top, .rules-indexed, .rules-pick, .rules-sets',
    '.rules-row, .rules-stats, .rules-price-seats, [data-price-group], .pre-two, .pre-listbox, .pre-tools, .pre-tscroll'].join(', ');
  const whole = (n) => n.matches(CONTROLS) || (!n.matches(NEST) && !!n.querySelector(CONTROLS));
  // The key of each node under box, as place() reads them on the next draw; a box of rows is marked as filled.
  function stamp(box) {
    const cs = Array.from(box.children), keys = keyed(cs);
    cs.forEach((c) => { c.dataset.key = keys.get(c); if (c.children.length) { c.dataset.filled = '1'; stamp(c); } });
    return box;
  }
  // A field's value and check are not in its markup: a kept field n (and each under it) takes its new copy's, which
  // the draw set from the record, the draft or the text typed.
  const FIELDS = 'input, select, textarea';
  function values(n, f) {
    const ns = [n, ...n.querySelectorAll(FIELDS)].filter((x) => x.matches(FIELDS)), fs = [f, ...f.querySelectorAll(FIELDS)].filter((x) => x.matches(FIELDS));
    ns.forEach((x, i) => {
      const y = fs[i];
      if (!y) return;
      if (x.value !== y.value) x.value = y.value;
      if (x.checked !== y.checked) x.checked = y.checked;
    });
  }
  // A part with text of its own beside its parts (a hint with a code span) shows f node by node: a text has its new
  // words, a part kept is put in place, another part is put in its place, and the nodes over f's count are taken out.
  function inline(n, f) {
    const xs = Array.from(f.childNodes);
    xs.forEach((x, i) => {
      const y = n.childNodes[i];
      if (!y) n.append(x);
      else if (y.nodeType === 3 && x.nodeType === 3) { if (y.data !== x.data) y.data = x.data; }
      else if (y.nodeType === 1 && x.nodeType === 1 && y.tagName === x.tagName && (!whole(x) || y.outerHTML === x.outerHTML)) put(y, x);
      else y.replaceWith(x);
    });
    while (n.childNodes.length > xs.length) n.lastChild.remove();
  }
  const said = (n) => Array.from(n.childNodes).some((c) => c.nodeType === 3 && c.textContent.trim());
  // The kept node n shows its new copy f: its attributes, then its text or its parts (each kept part shows its own
  // copy, and a part put in carries its own value), then its value when it is a field. A node drawn the same takes
  // the values of the fields under it, node for node.
  function put(n, f) {
    if (n === f) return;
    if (n.outerHTML === f.outerHTML) { values(n, f); return; }
    Array.from(n.attributes).forEach(({ name }) => { if (!f.hasAttribute(name)) n.removeAttribute(name); });
    Array.from(f.attributes).forEach(({ name, value }) => ctx.setAttr(n, name, value));
    const own = n.matches(FIELDS) ? [f.value, f.checked] : null;
    if (!f.children.length) ctx.setText(n, f.textContent);
    else if (said(f) || said(n) || !n.children.length) inline(n, f);
    else place(n, Array.from(f.children));
    if (own) { if (n.value !== own[0]) n.value = own[0]; if (n.checked !== own[1]) n.checked = own[1]; }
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
      if (o && o !== f && (o.tagName !== f.tagName || whole(f)) && o.outerHTML !== f.outerHTML) o.replaceWith(f);
    });
    ctx.list(box, fresh, (n) => keys.get(n), (f) => f, put).forEach((n) => n.classList.remove('enter'));
  }
  // A panel's sections (parts), made anew by its draw, in its box (.rules) with the panel's ctx (at): its long texts as
  // parts and its controls off while a change is out (lock) before they are compared, so that a part drawn the same
  // equals its copy.
  function placed(box, parts, lock, at) {
    ctx = at;
    const fresh = ctx.h('div', 'rules');
    fresh.append(...parts);
    lock(fresh);
    place(box, Array.from(stamp(fresh).children));
  }
  window.DASH_APP.part('rules-place', () => ({ placed }));
})();
