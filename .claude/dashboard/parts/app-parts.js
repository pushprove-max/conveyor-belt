// SPDX-License-Identifier: Apache-2.0
// Runs of text a panel draws as one string, drawn again as parts (textParts) once the panel is drawn: app-feed.js draw
// runs it on each panel's body, and the Rules tab and the setup run it at the end of each of their own draws (lock,
// panels/rules.js). The words are not changed: they are put in parts, with code spans and file paths as fill draws them
// (app-text.js). An earlier attempt's line is drawn as parts where it is made (earlierLine, for app-track.js). Part of
// app.js, which hands it `app` (its names, and its state through getters and setters) as it loads (DASH_APP.core);
// boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, chip, fill, h, labelledPart;
  const bindNames = () => ({ chip, fill, h, labelledPart } = app);
  // The shortest text drawn as a list of its sentences, and the shortest Metrics or Cost text drawn as its parts.
  const SENTENCES_MIN = 150, JOINED_MIN = 110;
  // A code span longer than this is drawn as its own code block (app.css .finding-code), not in the line.
  const CODE_MAX = 56;
  // The texts drawn as one list item a sentence: Health's next steps, a state's detail (stateBlock), a rule's words (on
  // the Rules tab and in the setup), a foot line and a hint.
  const SAID = '.check-next, .state-detail, .rules-what:not(code), .foot, .hint';
  // A card's title that is a review finding: "[P1] <path>:<line> <sentence>", the fix review's ids and a "[cleanup]"
  // mark after the level not drawn (as app-text.js FINDING reads them).
  const TITLE = /^\[(P[0-3])\]\s*(?:\[(?:E\d+|F\d+|cleanup)\]\s*)*((?:[A-Za-z0-9_.~-]+\/)*[A-Za-z0-9_.~-]+:\d+(?:[-–]\d+)?)[:,]?\s+(\S[\s\S]*)$/;
  // Each code span in el of more than CODE_MAX characters, a link to a file's line too, as its own code block.
  function codeBlocks(el) {
    el.querySelectorAll('code.why-code').forEach((c) => {
      if (c.textContent.length > CODE_MAX) c.classList.replace('why-code', 'finding-code');
    });
    return el;
  }
  // Text s as fill draws it, with no links (no repository is known here), into el.
  const filled = (el, s, cls) => codeBlocks(fill(el, s, null, new Set(), cls));
  // A text of SENTENCES_MIN characters or more with two sentences or more: one list item a sentence, after a "Next:"
  // label when it starts with one. Its textContent is kept: the space after "Next:" and each sentence's own space stay.
  // An element with elements in it (a link, a chip) is left as drawn.
  function sentenceList(el) {
    const text = el.textContent.trim();
    if (el.children.length || text.length < SENTENCES_MIN) return;
    // A copy of the lines: each moved into its item leaves the live list of children.
    const next = /^Next:(\s+)(\S[\s\S]*)$/.exec(text), lines = Array.from(filled(h('div'), next ? next[2] : text, 'text-sentence').children);
    if (lines.length < 2) return;
    const ul = h('ul', 'text-sentences');
    ul.append(...lines.map((s) => { const li = h('li'); li.append(s); return li; }));
    el.replaceChildren(...(next ? [h('span', 'board-label text-next', 'Next:'), next[1]] : []), ul);
    el.classList.add('is-sentences');
  }
  // A card's title that is a finding (TITLE): its level as a chip (P0 and P1 warn, P2 and P3 quiet), its sentence, and
  // its place as a code span. A title is read when it is plain text or only what fill drew of it (its sentence lines,
  // code spans and links: the Held group's cards with no GitHub issue, the Lanes preview); any other is left as drawn.
  const FILLED = 'span[class$="-line"], code, a';
  function findingTitle(el) {
    const plain = Array.from(el.querySelectorAll('*')).every((c) => c.matches(FILLED));
    const m = plain ? TITLE.exec(el.textContent.trim()) : null;
    if (!m) return;
    // The place as fill linked it (to the file in the repository) is kept, its code span drawn as the title's place.
    const link = Array.from(el.querySelectorAll('a')).find((a) => a.textContent === m[2] && a.querySelector('code'));
    if (link) link.querySelector('code').className = 'why-code title-at';
    el.replaceChildren(chip(m[1], m[1] === 'P0' || m[1] === 'P1' ? 'warn' : 'quiet'), ' ', fill(h('span', 'title-said'), m[3], null, new Set(), 'title'),
      ' ', link || h('code', 'why-code title-at', m[2]));
    codeBlocks(el);
  }
  // A Metrics or Cost cell or step line of JOINED_MIN characters or more that joins its parts with " · " (else "; "):
  // one small item a part, the first in bold. An element with elements in it is left as drawn.
  function joinedParts(el) {
    const t = el.textContent.trim(), sep = t.includes(' · ') ? ' · ' : t.includes('; ') ? '; ' : null;
    if (el.children.length || !sep || t.length < JOINED_MIN) return;
    const xs = t.split(sep).map((x) => x.trim()).filter(Boolean);
    if (xs.length < 2) return;
    const box = h('span', 'text-pills');
    box.append(...xs.map((x, i) => filled(h(i ? 'span' : 'strong', 'text-pill'), x, 'text-pill')));
    el.replaceChildren(box);
  }
  // Each run of text in root drawn as its parts, as said above; a run already drawn so is left, so a second pass over
  // the same rows changes nothing. Metrics' cells and step lines and Cost's cells only in those panels.
  function textParts(root) {
    if (!root || typeof root.querySelectorAll !== 'function') return root;
    root.querySelectorAll(SAID).forEach(sentenceList);
    root.querySelectorAll(TITLES).forEach(findingTitle);
    const panel = typeof root.closest === 'function' ? root.closest('#panel-metrics, #panel-cost') : null;
    if (panel) root.querySelectorAll(panel.id === 'panel-metrics' ? 'td, ol.timeline > li' : 'td').forEach(joinedParts);
    return root;
  }
  // An earlier attempt that ended (app-track.js earlierLines) as the parts of its closed line: the words "Earlier
  // attempt", its times, its duration and a bad "Ended" chip, then the labelled part "Ended because" with its reason.
  function earlierLine(times, long, reason) {
    const why = h('div', 'finding-parts earlier-why');
    labelledPart(why, 'Ended because', filled(h('span', 'earlier-reason'), reason, 'earlier'));
    return [h('strong', 'earlier-name', 'Earlier attempt'), ' ', h('span', 'board-from', times), ' ', h('span', 'board-from', long), ' ', chip('Ended', 'bad'), why];
  }
  // A row a panel keeps through a refresh (list()) shows what the same row drawn anew (fresh) shows, and stays the node
  // it is (renew). Each part of it (a child, and a child of its head, .row-main) is held with how it was drawn (made,
  // by marked): a part drawn the same stays the node it is, with what the parts drawing (textParts) made of it; a part
  // of text alone has its new text set in place; another part that changed is drawn anew in its place, and one that
  // left is taken out. A part a panel adds after the draw (no made) stays. A time's words and a fold's open state are
  // no change: a time counts on in place, and the reader opens and closes a fold.
  const CONTROLS = 'a[href], button, input, textarea, select, details, summary';
  const plain = (c) => {
    [c, ...c.querySelectorAll('time, details')].forEach((x) => {
      if (x.tagName === 'TIME') { x.textContent = ''; x.removeAttribute('title'); } else if (x.tagName === 'DETAILS') x.removeAttribute('open');
    });
    return c.outerHTML;
  };
  // How n was drawn: made, the whole part; shell, the part with no content; partKind, its tag and class, by which a part
  // drawn anew finds the part it was.
  function mark(n) {
    n.made = plain(n.cloneNode(true)); n.shell = plain(n.cloneNode(false)); n.partKind = `${n.tagName}.${n.className}`;
    if (n.matches('.row-main')) marked(n);
    return n;
  }
  function marked(box) { Array.from(box.children).forEach(mark); return box; }
  // The kept part o of text alone shows the text of f. A card's title (TITLES) is drawn as a finding on f first (f is
  // not on the page), and o takes f's parts node by node: a chip or place drawn the same stays, a text has its new
  // words, and another part is put in its place. So a kept title that is a finding is never drawn anew (#1936).
  const TITLES = '.row-main > .title, .board-title';
  function retext(o, f) {
    if (o.matches(TITLES)) findingTitle(f);
    if (!f.children.length && !o.children.length) { if (o.textContent !== f.textContent) o.textContent = f.textContent; return; }
    const xs = Array.from(f.childNodes);
    xs.forEach((x, i) => {
      const y = o.childNodes[i];
      if (!y) o.append(x);
      else if (y.nodeType === 3 && x.nodeType === 3) { if (y.data !== x.data) y.data = x.data; }
      else if (y.nodeType !== 1 || x.nodeType !== 1 || y.outerHTML !== x.outerHTML) y.replaceWith(x);
    });
    while (o.childNodes.length > xs.length) o.lastChild.remove();
  }
  function renew(box, fresh) {
    const old = Array.from(box.children).filter((n) => n.made !== undefined), used = new Set();
    let prev = null;
    Array.from(fresh.children).forEach((f) => {
      mark(f);
      let o = old.find((n) => !used.has(n) && n.partKind === f.partKind);
      if (o && o.made !== f.made) {
        if (o.shell === f.shell && !f.children.length && !f.matches(CONTROLS)) { retext(o, f); o.made = f.made; }
        else if (o.shell === f.shell && o.matches('.row-main')) { renew(o, f); o.made = f.made; }
        else { o.replaceWith(f); o = f; }
      } else if (!o) {
        if (prev) prev.after(f); else box.prepend(f);
        o = f;
      }
      used.add(o); prev = o;
    });
    old.forEach((n) => { if (!used.has(n)) n.remove(); });
  }
  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    return { textParts, earlierLine, marked, renew };
  });
})();
