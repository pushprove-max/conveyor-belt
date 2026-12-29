// SPDX-License-Identifier: Apache-2.0
// Board facts as parts, added to the text parts every panel shares (window.DASH_APP.text, findingText in app-text.js):
// a count tile (count), a measure (measure), a named thing (named) and a list of them (names), as the five rules of the Board's facts draw
// them, and the issue a card names (issueRef). A state stays the Board's chip; a reason in words stays a sentence. Each sets only text (textContent), class
// names and attributes, and a bar's width through the style object: no HTML from the text and no style attribute in
// the markup, so the page's CSP holds. Their look is ct-panels.css's (.fact-*). Part of app.js, which hands it `app` as it
// loads (DASH_APP.core); boot.js loads it after app-format.js.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, h;
  const bindNames = () => ({ h } = app);
  const KINDS = ['ok', 'warn', 'bad', 'info'];
  // A count tile: the number first, bold and mono, then the word. kind (ok, warn, bad or info; any other is none)
  // colours the number only; a count of 0 is dim, whatever its kind.
  function count(n, word, kind) {
    const el = h('span', `fact-count${KINDS.includes(kind) ? ` fact-${kind}` : ''}${Number(n) === 0 && String(n).trim() !== '' ? ' fact-zero' : ''}`);
    el.append(h('b', 'fact-n', n), h('span', 'fact-word', word));
    return el;
  }
  // The number in a value such as 7, "7" or "$3"; null when there is none.
  const amount = (v) => { const m = /-?\d+(?:\.\d+)?/.exec(String(v ?? '').replace(/,/g, '')); return m ? Number(m[0]) : null; };
  // A measure: the label over its value. With of given, the value reads "value of of" and a 90 px bar shows the
  // share after it: 0 when either is not a number or of is not above 0, never above the whole bar. With of '%', the
  // value is a share in percent ("33%"): it reads as it is, and the bar shows it of 100. share (0 to 1), when a number,
  // is the bar's share in place of that, for values that are not plain amounts (a clock time, "3:10 of 10:00").
  // With no of, a value that is a node (a code span, a link) is drawn as it is.
  function measure(label, value, of, share) {
    const el = h('span', 'fact-measure'), v = h('span', 'fact-value');
    el.append(h('span', 'fact-label', label), v);
    if (of === undefined || of === null) { if (value instanceof window.Node) v.append(value); else v.textContent = String(value); return el; }
    const said = of === '%' ? String(value) : `${value} of ${of}`, x = amount(value), all = of === '%' ? 100 : amount(of);
    const part = typeof share === 'number' && Number.isFinite(share) ? share : x !== null && all !== null && all > 0 ? x / all : 0;
    v.append(said, ' ', factBar(part, said));
    el.classList.add('fact-share');
    return el;
  }
  function factBar(part, said) {
    const bar = h('span', 'fact-bar'), fill = h('span', 'fact-fill');
    bar.setAttribute('role', 'img');
    bar.setAttribute('aria-label', said);
    fill.style.width = `${Math.round(Math.max(0, Math.min(100, 100 * part)))}%`;
    bar.append(fill);
    return bar;
  }
  // A thing with a name: an issue or a card is a link chip (to href when it is a web address or one of this page's,
  // a GitHub page in a new tab; with no such href, the chip without a link); a file, a test, a rule, a lane or a commit
  // is a code span, as the Board draws code; any other kind is its text.
  function named(kind, text, href) {
    if (kind === 'issue' || kind === 'card') {
      const cls = `fact-id fact-${kind}`, to = typeof href === 'string' ? href : '';
      if (/^https?:\/\//.test(to)) return app.findingText.linkTo(String(text), to, cls);
      const el = h(/^[?#]/.test(to) ? 'a' : 'span', cls, text);
      if (el.localName === 'a') el.href = to;
      return el;
    }
    return ['file', 'test', 'rule', 'lane', 'commit'].includes(kind) ? h('code', `why-code fact-${kind}`, text) : h('span', null, text);
  }
  // How many names a list shows before its "N more" button (names).
  const NAMES_SHOWN = 3;
  // A list of names, in one of two forms, told apart by the first argument (a kind is text):
  // names(kind, list, hrefOf): names of one kind (tests, files), each as named() draws it, side by side. Names that are
  // not text, or are empty, are left out. hrefOf(i), when given, gives the href of the list's item i, as named() takes
  // it (an issue's or a card's link): by place, so two items with the same text in two projects keep their own links.
  // names(items, kind, part): each item drawn by part (a node, or text), else as it is when it is a node, else
  // named(kind, item); ", " between them. An empty or missing list is an empty span.
  // at, last in both forms, is the list's place (the card and the line it is on): two lists of the same names in two
  // places open apart. A list with no place is one of its names alone.
  // Both forms are drawn by nameList, the one list with an "N more" button.
  function names(...args) {
    if (typeof args[0] !== 'string') return namesOfItems(...args);
    const [kind, list, hrefOf, at] = args;
    const all = (Array.isArray(list) ? list : []).map((x, i) => [x, i]).filter(([x]) => typeof x === 'string' && x);
    return nameList(all.map(([x, i]) => named(kind, x, typeof hrefOf === 'function' ? hrefOf(i) : undefined)), '', at);
  }
  function namesOfItems(items, kind, part, at) {
    const draw = (x) => (typeof part === 'function' ? part(x) : x instanceof window.Node ? x : named(kind, String(x)));
    return nameList((Array.isArray(items) ? items : []).map(draw), ', ', at);
  }
  // The lists opened with "N more", each by its place and the texts of its names: a redraw of the same names in the
  // same place draws the list open, so it is the same as the list on the page, and the Board keeps that one open in
  // place (parts/board-rows.js and app-parts.js renew keep a part drawn the same; app-parts.js edited has the parts
  // over the list hold it as opened).
  const opened = new Set();
  // Each list's key, by its element. A name that holds a list of its own (a card's slices) gives that list's key in
  // place of its text, so opening the inner list leaves the key of the list around it, and that list, as it was.
  const keys = new WeakMap();
  const keyText = (x) => (keys.has(x) ? keys.get(x) : x.nodeType === 1 ? [...x.childNodes].map(keyText).join('') : x.textContent);
  // What takes the focus in a name (a link, a button).
  const FOCUSABLE = 'a[href], button';
  // The drawn names (nodes or text), sep between them: the first NAMES_SHOWN, then one button "N more" that puts the
  // others in its place, in their order. The focus goes to the first of them that takes it, else to the list, so Tab
  // goes on through the names it opened.
  function nameList(drawn, sep, at) {
    const nodes = drawn.map((x) => (x instanceof window.Node ? x : document.createTextNode(String(x))));
    const el = h('span', 'fact-names'), key = JSON.stringify([typeof at === 'string' ? at : '', ...nodes.map(keyText)]);
    keys.set(el, key);
    const add = (to, xs, from) => xs.forEach((x, i) => { if (sep && from + i) to.append(sep); to.append(x); });
    const open = nodes.length > NAMES_SHOWN && opened.has(key);
    add(el, open ? nodes : nodes.slice(0, NAMES_SHOWN), 0);
    if (open) el.tabIndex = -1;
    if (open || nodes.length <= NAMES_SHOWN) return el;
    const rest = nodes.slice(NAMES_SHOWN), more = h('button', 'btn fact-more', `${rest.length} more`);
    more.type = 'button';
    // The list is the one of the button clicked (e.currentTarget): a panel drawn in place (ctx.patch) keeps the button on
    // the page and gives it this copy's click, so el and more here can be the copy, not on the page.
    more.addEventListener('click', (e) => {
      const btn = e.currentTarget instanceof window.Element ? e.currentTarget : more, list = btn.parentElement || el;
      opened.add(key);
      app.edited(list, () => {
        btn.remove();
        add(list, rest, NAMES_SHOWN);
        list.tabIndex = -1;
      });
      const to = rest.map((x) => (x.nodeType !== 1 ? null : x.matches(FOCUSABLE) ? x : x.querySelector(FOCUSABLE))).find(Boolean);
      DASH_FOCUS.focusInto(to || list);
    });
    el.append(more);
    return el;
  }

  // issueRef(url, r): an issue a card names (r: n or "#n" of this card's repository, "KEY-n" tracker key, "owner/repo#n" of another, "repo #n"
  // of another of the same owner, as snapshot/cards.py needs writes it), as issueLink takes it: {issue, name, url}. name
  // is r as written, for another repository's issue only; url is its address from the card's own issue address
  // url (supporting /issues/N and GitLab /-/issues/N), null when url is no valid issue address. null when r is no such issue.
  const OWN_REF = /^#[1-9][0-9]*$/, KEY_REF = /^[A-Z][A-Z0-9]*-[1-9][0-9]*$/, OTHER_REF = /^([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)#([1-9][0-9]*)$/;
  const SAME_REF = /^((?=[0-9_.-]*[A-Za-z])[A-Za-z0-9_.-]+) #([1-9][0-9]*)$/;
  function issueRef(url, r) {
    const at = app.findingText.issueUrl(url) ? url : null, s = String(r);
    const swap = (re, to) => (at && re.test(at) ? at.replace(re, to) : null);
    const own = typeof r === 'number' ? r : OWN_REF.test(s) ? Number(s.slice(1)) : null;
    if (own !== null) return { issue: own, url: swap(/\/\d+$/, `/${own}`) };
    if (KEY_REF.test(s)) return { issue: Number(s.split('-').pop()), name: s, url: swap(/\/[A-Z][A-Z0-9]*-[1-9][0-9]*$/, `/${s}`) };
    const o = OTHER_REF.exec(s);
    if (o) return { issue: Number(o[2]), name: o[0], url: swap(/[^/]+\/[^/]+(\/-\/issues|\/issues)\/\d+$/, `${o[1]}$1/${o[2]}`) };
    const m = SAME_REF.exec(s);
    return m ? { issue: Number(m[2]), name: m[0], url: swap(/[^/]+(\/-\/issues|\/issues)\/\d+$/, `${m[1]}$1/${m[2]}`) } : null;
  }

  function slotPips(cap, used) {
    const pips = h('span', 'slot-pips');
    for (let i = 0; i < cap; i++) pips.append(h('i', i < used ? 'used' : null));
    return pips;
  }

  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    Object.assign(app.findingText, { count, measure, factBar, named, names, issueRef, slotPips });
    return {};
  });
})();
