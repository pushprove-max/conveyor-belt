// SPDX-License-Identifier: Apache-2.0
// Board facts as parts, added to the text parts every panel shares (window.DASH_APP.text, findingText in app-text.js):
// a count tile (count), a measure (measure), a named thing (named) and a list of them (names), as the five rules of the Board's facts draw
// them. A state stays the Board's chip; a reason in words stays a sentence. Each sets only text (textContent), class
// names and attributes, and a bar's width through the style object: no HTML from the text and no style attribute in
// the markup, so the page's CSP holds. Their look is ct-shell.css's (.fact-*). Part of app.js, which hands it `app` as it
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
    const bar = h('span', 'fact-bar'), fill = h('span', 'fact-fill');
    bar.setAttribute('role', 'img');
    bar.setAttribute('aria-label', said);
    const part = typeof share === 'number' && Number.isFinite(share) ? share : x !== null && all !== null && all > 0 ? x / all : 0;
    fill.style.width = `${Math.round(Math.max(0, Math.min(100, 100 * part)))}%`;
    bar.append(fill);
    v.append(said, ' ', bar);
    el.classList.add('fact-share');
    return el;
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
  // A list of names of one kind (tests, files), each as named() draws it: the first 3, then one button "N more"
  // that shows the others in its place and gives the focus to the list. Names that are not text, or are empty, are
  // left out. hrefOf(i), when given, gives the href of the list's item i, as named() takes it (an issue's or a card's
  // link): by place, so two items with the same text in two projects keep their own links.
  function names(kind, list, hrefOf) {
    const all = (Array.isArray(list) ? list : []).map((x, i) => [x, i]).filter(([x]) => typeof x === 'string' && x), el = h('span', 'fact-names');
    const one = ([x, i]) => named(kind, x, typeof hrefOf === 'function' ? hrefOf(i) : undefined);
    el.append(...all.slice(0, 3).map(one));
    if (all.length > 3) {
      const more = h('button', 'btn fact-more', `${all.length - 3} more`);
      more.type = 'button';
      more.addEventListener('click', () => {
        more.replaceWith(...all.slice(3).map(one));
        el.tabIndex = -1;
        el.focus();
      });
      el.append(more);
    }
    return el;
  }

  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    Object.assign(app.findingText, { count, measure, named, names });
    return {};
  });
})();
