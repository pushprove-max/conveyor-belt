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
  // A row's key: the id its data gives it (a rule, a group of rules, an issue, a card, a preset, a model, a seat, a
  // figure, an action, a lane kind, a queue tier), else its tag and class. Rows of one box with the same key are told
  // apart by their place among them (keyed).
  const IDS = ['rule', 'set', 'issue', 'card', 'group', 'preset', 'model', 'seat', 'figure', 'act', 'kind', 'tier'];
  function keyOf(n) {
    const id = how.ids.find((k) => n.dataset[k] !== undefined);
    return id ? `${n.tagName}:${id}:${n.dataset[id]}` : `${n.tagName}.${n.className}`;
  }
  function keyed(nodes) {
    const seen = new Map();
    return new Map(nodes.map((n) => { const k = keyOf(n), i = seen.get(k) || 0; seen.set(k, i + 1); return [n, i ? `${k}#${i}` : k]; }));
  }
  // Rules keeps controls and takes the new draw's handlers. Tests names the boxes it fills a level down (nest)
  // and the controls it keeps (stay). Its other controls come anew, except for a field in use (graft).
  const CONTROLS = 'a[href], button, input, textarea, select, label, summary';
  const RULES = { ids: IDS };
  const whole = (n) => !n.matches(how.nest) && (n.matches(CONTROLS) || !!n.querySelector(CONTROLS));
  // A panel may name the controls it keeps (how.stay: those whose handlers read only the page and the panel's state,
  // or are their onclick or onchange, which the kept node takes from its new copy: handlers). Then such a control, and
  // a part that holds only such controls, is kept and shows its new copy, its markup the same or not; every other
  // control, and each part that holds one, is put in as its new copy at each draw.
  const stays = (n) => !how.stay || [n, ...n.querySelectorAll(CONTROLS)].every((x) => !x.matches(CONTROLS) || x.matches(how.stay));
  const anew = (o, f) => o.tagName !== f.tagName || (how !== RULES && whole(f) && !(how.stay && stays(f)));
  // A kept control's handler set as a property (onclick, onchange) is its new copy's: it reads the new snapshot.
  const ON = ['onclick', 'onchange'];
  // A field's listeners can also write to its neighbours without a redraw (model results, draft notes and totals).
  const LIVE = 'button, input, select, textarea, .rules-model > .chip, .rules-in-force, .rules-price-lines, .rules-model-more, .rules-model-note, .rules-would, .rules-suite, .rules-spine-more, .rules-spine-total';
  function handlers(n, f) {
    if (how === RULES && n.matches(LIVE)) ctx.carry(n, f);
    else if (n.matches(CONTROLS)) ON.forEach((k) => { if (n[k] !== f[k]) n[k] = f[k]; });
  }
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
  // takes its new copy's, which the draw set from the record, the draft or the text typed. Each kept descendant also
  // takes its new copy's on() handlers (carry), and each kept control its onclick/onchange handlers.
  const FIELDS = 'input, select, textarea';
  function field(x, y) {
    if (x.value !== y.value) x.value = y.value;
    if (x.checked !== y.checked) x.checked = y.checked;
    if (x.indeterminate !== y.indeterminate) x.indeterminate = y.indeterminate;
  }
  function values(n, f) {
    const all = (x) => [x, ...x.querySelectorAll('*')], ns = all(n), fs = all(f);
    ns.forEach((x, i) => {
      const y = fs[i];
      if (!y) return;
      if (i) carry(x, y);
      if (x.matches(FIELDS)) field(x, y);
      handlers(x, y);
    });
  }
  // The field the user is in (FIELDS, with the focus) stays the node it is when its new copy is drawn the same: put in
  // as its copy, an open list of a select closes, and a key typed in a field can be lost. It takes its copy's value
  // and its handlers and listeners, and its copy, which those handlers and the parts beside it in its draw read and
  // set, reads and sets it: so it acts on the snapshot now, as a control put in as its new copy does (ctx.carry: the
  // carry of parts/app-parts.js, as a control that patch keeps takes it).
  function keep(n, f) {
    field(n, f);
    ctx.carry(n, f);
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
    ctx.focusQuiet(b);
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
  // A space between two controls also occupies a slot. Skipping it moves the second control on each draw.
  const said = (n) => Array.from(n.childNodes).some((c) => c.nodeType === 3 && (how === RULES || c.textContent.trim()));
  // The kept node n (a box of rows, a part with no control, or a control the panel keeps) shows its new copy f: its
  // handlers (carry), its attributes, then its text or its parts (each kept part shows its own copy, each other control
  // comes anew), then its value and handlers when it is a field or a control. A part drawn the same with no control
  // under it, or with only controls the panel keeps, takes the values of the fields under it and the handlers of the
  // controls, node for node.
  function attrs(n, f) {
    if (n.open && f.matches('details.rule-help, details.audit-coverage-details')) f.open = true;
    Array.from(n.attributes).forEach(({ name }) => { if (!f.hasAttribute(name)) n.removeAttribute(name); });
    Array.from(f.attributes).forEach(({ name, value }) => ctx.setAttr(n, name, value));
  }
  function put(n, f) {
    if (n === f) return;
    carry(n, f);
    const same = how === RULES ? n.isEqualNode(f)
      : (how.stay ? stays(f) : !f.querySelector(CONTROLS)) && n.outerHTML === f.outerHTML;
    if (same) { values(n, f); return; }
    attrs(n, f);
    // Read before its parts move: a select whose options are put in n has no value of its own.
    const own = n.matches(FIELDS) ? { value: f.value, checked: f.checked, indeterminate: f.indeterminate } : null;
    if (!f.children.length) ctx.setText(n, f.textContent);
    else if (said(f) || said(n) || !n.children.length) inline(n, f);
    else place(n, Array.from(f.children));
    if (own) field(n, own);
    handlers(n, f);
  }
  // The rows fresh (new nodes, stamped) in box, in that order. A part that holds a control, or whose tag changed, is
  // put in as its new copy before the rows are put in place (list keeps the node it finds).
  function place(box, fresh) {
    // A control can refill its list between draws. Give those rows distinct keys before list() matches them.
    if (how === RULES && Array.from(box.children).some((n) => n.dataset.key === undefined)) stamp(box);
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
  // equals its copy. how: the panel's ids (keyOf) and any limits on the controls it keeps (stays).
  function placed(box, make, lock, at, way = RULES) {
    ctx = at; how = way;
    const fresh = ctx.h('div', 'rules');
    fresh.append(...make());
    lock(fresh);
    place(box, Array.from(stamp(fresh).children));
  }
  window.DASH_APP.part('rules-place', () => ({ placed, on }));
})();
