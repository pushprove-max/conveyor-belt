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
  let app, chip, codeBox, fill, h, labelledPart;
  const bindNames = () => ({ chip, codeBox, fill, h, labelledPart } = app);
  // The shortest text drawn as a list of its sentences, and the shortest Metrics or Cost text drawn as its parts.
  const SENTENCES_MIN = 150, JOINED_MIN = 110;
  // A code span longer than this is drawn as its own code block (ct-panels.css .finding-code), not in the line.
  const CODE_MAX = 56;
  // The texts drawn as one list item a sentence: Health's next steps, a state's detail (stateBlock), a rule's words (on
  // the Rules tab and in the setup), a foot line and a hint.
  const SAID = '.check-next, .state-detail, .rules-what:not(code), .foot, .hint';
  // A card's title that is a review finding: "[P1] <path>:<line> <sentence>", the marks after the level (m[2]) drawn as
  // markChips draws them (as app-text.js FINDING reads them).
  const TITLE = /^\[(P[0-3])\]\s*((?:\[(?:E\d+|F\d+|cleanup|visible-unapproved)\]\s*)*)((?:[A-Za-z0-9_.~-]+\/)*[A-Za-z0-9_.~-]+:\d+(?:[-–]\d+)?)[:,]?\s+(\S[\s\S]*)$/;
  // A finding's level as a chip: P0 and P1 warn, P2 and P3 quiet.
  const levelChip = (p) => chip(p, p === 'P0' || p === 'P1' ? 'warn' : 'quiet');
  // The tags fill draws as chips (tagged): a session's [likely] or [uncertain] (conveyor/rules/card-core.md), in any
  // case and at any place in a text, and a review finding's [P0] to [P3] level and [E<n>] ID (E1, E2 and on, E10 too:
  // donewhen.sh numbered()) in the run of marks that leads a sentence or a line (MARKS), after a label in capitals
  // ("OUTSIDE: [P3]") too, other marks between them ("[P3][cleanup] [E3]"). A "[P1]" a proof quotes inside a sentence stays text, and so does other bracketed text.
  const TAG = /\[(likely|uncertain)\]/gi, MARK = /\[(P[0-3]|E[1-9]\d*)\]/g;
  const MARKS = /(?:^|(?<=\n))[ \t]*(?:[A-Z]+:[ \t]*)?(?:\[(?:[A-Za-z]+[0-9]*|visible-unapproved)\][ \t]*)+/g;
  // A tag's chip, its word with no brackets. data-tag is the tag as written, which findingTitle reads back.
  function tagChip(t) {
    const w = t.toLowerCase(), c = t[0] === 'P' ? levelChip(t) : t[0] === 'E' ? chip(t, 'quiet') : chip(w[0].toUpperCase() + w.slice(1), w === 'likely' ? 'info' : 'warn');
    if (t[0] !== 'P') c.title = t[0] === 'E' ? `ID of the finding ${t}, kept from one review to the next` : `Not verified by the session: ${w}`;
    c.dataset.tag = t;
    return c;
  }
  // Text s with its tags (TAG, and each MARK of a MARKS run; one at the start of s only when lead: s starts a sentence)
  // given to put as chips, and each run of text between them to text, in order, the words unchanged.
  function tagged(s, lead, text, put) {
    const tags = Array.from(s.matchAll(TAG), (m) => [m.index, m[0].length, m[1]]);
    for (const r of s.matchAll(MARKS)) if (lead || r.index) for (const m of r[0].matchAll(MARK)) tags.push([r.index + m.index, m[0].length, m[1]]);
    let at = 0;
    for (const [i, n, t] of tags.sort((a, b) => a[0] - b[0])) { if (i > at) text(s.slice(at, i)); put(tagChip(t)); at = i + n; }
    if (at < s.length) text(s.slice(at));
  }
  // The chips of a finding's run of marks after its level (s: "[E1] ", "[cleanup] [E3]"), as tagged draws them: each
  // [E<n>] a chip. Other marks and [F<n>] ids are not drawn.
  function markChips(s) {
    const chips = [];
    tagged(s, true, () => {}, (c) => chips.push(c));
    return chips;
  }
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
  // label when it starts with one. Its textContent is kept, but for a tag fill draws as its chip, with no brackets
  // (tagged): the space after "Next:" and each sentence's own space stay.
  // An element with elements in it (a link, a chip) is left as drawn. A text not drawn as a list keeps its "Next:" as
  // the same label (nextLabel), so a short next step and a long one show it alike (issue 2641).
  function sentenceList(el) {
    const text = el.textContent.trim();
    if (el.children.length || text.length < SENTENCES_MIN) return nextLabel(el);
    // A copy of the lines: each moved into its item leaves the live list of children.
    const next = /^Next:(\s+)(\S[\s\S]*)$/.exec(text), lines = Array.from(filled(h('div'), next ? next[2] : text, 'text-sentence').children);
    if (lines.length < 2) return nextLabel(el);
    const ul = h('ul', 'text-sentences');
    ul.append(...lines.map((s) => { const li = h('li'); li.append(s); return li; }));
    el.replaceChildren(...(next ? [h('span', 'board-label text-next', 'Next:'), next[1]] : []), ul);
    el.classList.add('is-sentences');
  }
  // The "Next:" that starts el's first text, drawn as the text-next label sentenceList gives a list; the rest of the text
  // and the nodes after it (a link) stay as they are, so textContent is kept. One drawn so already starts with the label.
  function nextLabel(el) {
    const t = el.firstChild;
    if (!t || t.nodeType !== 3 || !/^Next:/.test(t.data)) return;
    t.data = t.data.slice(5);
    el.insertBefore(h('span', 'board-label text-next', 'Next:'), t);
  }
  // A card's title that is a finding (TITLE): its level as a chip (P0 and P1 warn, P2 and P3 quiet), its sentence, and
  // its place as a code span. A title is read when it is plain text or only what fill drew of it (its sentence lines,
  // code spans, links and tag chips: the Held group's cards with no GitHub issue, the Lanes preview); any other is left
  // as drawn. A tag chip fill drew (tagged) is read as its tag in brackets, as the title was written.
  const FILLED = 'span[class$="-line"], code, a, .chip[data-tag], .chip[data-tag] *';
  const untag = (el) => { el.querySelectorAll('.chip[data-tag]').forEach((c) => c.replaceWith(`[${c.dataset.tag}]`)); return el; };
  // The nodes of a title fill drew from its sentence on (at: where the sentence starts in el's text), moved out of el:
  // its code spans and its links to the repository kept, as fill's text has no backticks left to draw them again.
  // Each sentence line is a title line, drawn in the title's line.
  function saidOf(el, at) {
    const walk = el.ownerDocument.createTreeWalker(el, 4), range = el.ownerDocument.createRange();
    for (let n = walk.nextNode(), seen = 0; n; seen += n.data.length, n = walk.nextNode()) {
      if (seen + n.data.length > at) { range.setStart(n, at - seen); break; }
    }
    range.setEnd(el, el.childNodes.length);
    const said = h('span', 'title-said');
    said.append(range.extractContents());
    said.querySelectorAll('span[class$="-line"]').forEach((s) => { s.className = 'title-line'; });
    return said;
  }
  function findingTitle(el) {
    const plain = !el.children.length || Array.from(el.querySelectorAll('*')).every((c) => c.matches(FILLED));
    if (!plain) return;
    const text = el.children.length && el.querySelector('.chip[data-tag]') ? untag(el.cloneNode(true)).textContent : el.textContent;
    const trimmed = text.trim(), m = TITLE.exec(trimmed);
    if (!m) return;
    if (el.children.length) untag(el);
    // A title fill drew keeps its sentence's nodes; a plain one is drawn through fill here (no repository is known).
    const at = text.length - text.trimStart().length + trimmed.length - m[4].length;
    const said = el.children.length ? saidOf(el, at) : fill(h('span', 'title-said'), m[4], null, new Set(), 'title');
    // The place as fill linked it (to the file in the repository) is kept, its code span drawn as the title's place:
    // looked for once the sentence's nodes are moved out, so a link in the sentence that names the same place stays there.
    const link = Array.from(el.querySelectorAll('a')).find((a) => a.textContent === m[3] && a.querySelector('code'));
    if (link) link.querySelector('code').className = 'why-code title-at';
    el.replaceChildren(levelChip(m[1]), ...markChips(m[2]).flatMap((c) => [' ', c]), ' ', said, ' ', link || h('code', 'why-code title-at', m[3]));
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
  // at: the panel root is in, for a root not on the page yet (patch draws its fresh nodes as parts before it compares them).
  function textParts(root, at) {
    if (!root || typeof root.querySelectorAll !== 'function') return root;
    root.querySelectorAll(SAID).forEach(sentenceList);
    root.querySelectorAll(TITLES).forEach(findingTitle);
    const panel = at || (typeof root.closest === 'function' ? root.closest('#panel-metrics, #panel-cost') : null);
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
  // it is (renew). Each part of it (a child, and a child of an INNER part) is held with how it was drawn (made,
  // by marked): a part drawn the same stays the node it is, with what the parts drawing (textParts) made of it; a part
  // of text alone has its new text set in place; another part that changed is drawn anew in its place (the focus in it,
  // and a field's caret, go to its copy: heldFocus), and one that left is taken out. A part a panel adds after the draw
  // (no made) stays. A time's words and a fold's open state are no change: a time counts on in place, and the reader
  // opens and closes a fold.
  const CONTROLS = 'a[href], button, input, textarea, select, details, summary';
  // renew updates the children of a row's head (.row-main) and its .queue-body so a rename keeps the title and link.
  // A Board card's open Depends on… form (.board-deps) lists other issues' titles. Replacing the whole form
  // when one is renamed would lose the caret in its text field. A blocked card's fold
  // (.block-more) holds its output (details.output, added after mark() by outputOf()): renewing its children keeps the
  // fold and output in place when a filled-then-closed timeline shell differs on refresh. Its fold More (.fm-more) holds
  // the card's seats and Done when in the same way.
  const INNER = '.row-main, .queue-body, .board-deps, .block-more, .fm-more';
  // Normalized markup of n (live DOM is never mutated): strips <time> words/title and <details> open on a clone only
  // when n or a descendant is a time or details element.
  const plain = (n) => {
    if (n.tagName !== 'TIME' && n.tagName !== 'DETAILS' && (!n.children.length || !n.querySelector('time, details'))) return n.outerHTML;
    const c = n.cloneNode(true);
    [c, ...c.querySelectorAll('time, details')].forEach((x) => {
      if (x.tagName === 'TIME') { x.textContent = ''; x.removeAttribute('title'); } else if (x.tagName === 'DETAILS') x.removeAttribute('open');
    });
    return c.outerHTML;
  };
  const shellOf = (n) => {
    if (!n.childNodes.length && n.tagName !== 'TIME' && n.tagName !== 'DETAILS') return n.outerHTML;
    const c = n.cloneNode(false);
    if (c.tagName === 'TIME') c.removeAttribute('title');
    else if (c.tagName === 'DETAILS') c.removeAttribute('open');
    return c.outerHTML;
  };
  // How n was drawn: made, the whole part; shell, the part with no content; partKind, its tag and class, by which a part
  // drawn anew finds the part it was.
  function mark(n) {
    n.made = plain(n); n.shell = shellOf(n); n.partKind = `${n.tagName}.${n.className}`;
    if (n.matches(INNER)) marked(n);
    return n;
  }
  function marked(box) { Array.from(box.children).forEach(mark); return box; }
  // A part drawn anew (f, in place of o) keeps the folds the reader left open in o: each open <details> of o, the part
  // itself or one in it, opens the one of f at the same place: the same path of tags and classes down from the part,
  // each step the same place among its parent's children of that tag and classes (the second "track-detail" of o is
  // the second of f). A fold that is in o and not in f (a part drawn after the patch) moves no other fold's place.
  // Needs you's "Every step" in a row whose times a new Time drew again.
  function keepOpen(o, f) {
    const placeOf = (n, top) => {
      const path = [];
      for (let x = n; x !== top; x = x.parentElement) {
        const same = Array.from(x.parentElement.children).filter((y) => y.tagName === x.tagName && y.className === x.className);
        path.unshift(`${x.tagName}.${x.className}#${same.indexOf(x)}`);
      }
      return path.join('/');
    };
    const folds = (n) => [n, ...n.querySelectorAll('details')].filter((d) => d.tagName === 'DETAILS').map((d) => [placeOf(d, n), d]);
    const open = new Set(folds(o).filter(([, d]) => d.open).map(([k]) => k));
    folds(f).forEach(([k, d]) => { if (open.has(k)) d.open = true; });
  }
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
        if (o.shell === f.shell && (!f.children.length || o.matches(TITLES)) && !f.matches(CONTROLS)) { const held = heldFocus(o); retext(o, f); giveFocus(held, o); o.made = f.made; }
        else if (o.shell === f.shell && o.matches(INNER)) { renew(o, f); o.made = f.made; }
        else {
          // The focus in o (a list's name opened with "N more") goes to the same node in f, as place() gives it (heldFocus).
          const held = heldFocus(o); keepOpen(o, f); o.replaceWith(f); giveFocus(held, f); o = f;
        }
      } else if (!o) {
        if (prev) prev.after(f); else box.prepend(f);
        o = f;
      }
      // A kept node drawn the same as f takes f's paint (depPicked in parts/app-text.js): the data it paints from is
      // not in made, and o's own paint still holds the data of its older draw.
      if (o !== f && f.paint) o.paint = f.paint;
      used.add(o); prev = o;
    });
    old.forEach((n) => { if (!used.has(n)) n.remove(); });
  }
  // A panel drawn in place (#1940, part 6 of #1930; ctx.patch): box, a node on the page, shows the nodes fresh (nodes
  // and strings its draw made anew, as it made them for replaceChildren) and keeps its own nodes. A child of fresh with
  // a data-key (a row: the id its data carries) takes the child of box with that key; another takes the next child of
  // box of its kind (tag, first class and data-act) that is not keyed. A child kept is made like its copy (morph), a
  // child that came is put in, and one that left is taken out: so a row, its title and an open fold stay the nodes they
  // are. A keyed child whose key is once in box and once in fresh is that node wherever fresh puts it: a Health check
  // that turns failing moves from the fold to the list, the same node. A node of fresh that is already in box (a list a
  // panel fills itself, ctx.list, and its Show more box kept) stays as it is. The fresh nodes are drawn as parts first
  // (textParts), as the page draws the box after the draw.
  const CONTROLS_NOW = 'button, input, select, textarea';
  // A control o drawn the same as f: its tag, attributes and parts (isEqualNode, which draws neither as text), its
  // value and its checked state (properties a draw sets with no attribute).
  const sameControl = (o, f) => o.isEqualNode(f) && o.value === f.value && o.checked === f.checked;
  // The listeners each control was given (heard: type, handler, options; one the control lost is taken off as the DOM
  // matches it: type, handler and capture), so that a control kept for its copy takes the copy's (carry).
  const heard = new WeakMap(), ET = window.EventTarget.prototype, listen = ET.addEventListener, unlisten = ET.removeEventListener;
  const capOf = (p) => Boolean(p && typeof p === 'object' ? p.capture : p);
  ET.addEventListener = function (type, fn, p) {
    if (fn && this instanceof window.Element && this.matches(CONTROLS_NOW)) heard.set(this, [...(heard.get(this) || []), [type, fn, p]]);
    return listen.call(this, type, fn, p);
  };
  ET.removeEventListener = function (type, fn, p) {
    const was = heard.get(this);
    if (was) heard.set(this, was.filter(([t, g, q]) => t !== type || g !== fn || capOf(q) !== capOf(p)));
    return unlisten.call(this, type, fn, p);
  };
  // A control o kept for its copy f drawn the same acts as f: f's handlers read the data of the draw now, and the
  // node they were made on, f. So o takes f's listeners and its on-handlers in place of its own, and f
  // reads and writes o for what a handler reads or changes on its own node (a Select all's check, the words and the
  // arming of ctx.twice, and its label put back when the arming ends, a Stop's disabled state, a button its answer
  // hides), as a kept field does on the Rules page (parts/rules-place.js keep).
  // A handler that asks whether a node is its own (===) reads its node as e.currentTarget: f is not o.
  const AS = ['value', 'checked', 'selectedIndex', 'indeterminate', 'disabled', 'hidden', 'textContent', 'title', 'dataset', 'classList', 'selectionStart', 'selectionEnd', 'files'];
  const BY = ['closest', 'focus', 'blur', 'getAttribute', 'setAttribute', 'removeAttribute', 'hasAttribute', 'toggleAttribute', 'setSelectionRange', 'replaceChildren', 'append', 'querySelector', 'click'];
  const ONS = ['onclick', 'onchange', 'oninput', 'onkeydown'];
  function carry(o, f) {
    (heard.get(o) || []).forEach(([t, fn, p]) => unlisten.call(o, t, fn, p));
    const now = heard.get(f) || [];
    now.forEach(([t, fn, p]) => listen.call(o, t, fn, p));
    heard.set(o, now);
    ONS.forEach((k) => { if (o[k] !== f[k]) o[k] = f[k]; });
    AS.forEach((k) => Object.defineProperty(f, k, { configurable: true, get: () => o[k], set: (v) => { o[k] = v; } }));
    BY.forEach((k) => Object.defineProperty(f, k, { configurable: true, value: (...a) => o[k](...a) }));
  }
  // A field the owner types in: one a key was typed into since the focus came to it (typed) is kept through a refresh.
  const TYPED = 'textarea, input:not([type]), input[type="text"], input[type="search"], input[type="number"], input[type="email"], input[type="url"], input[type="tel"], input[type="password"]';
  document.addEventListener('input', (e) => { const t = e.target; if (t && typeof t.matches === 'function' && t.matches(TYPED)) t.typed = true; }, true);
  document.addEventListener('focusout', (e) => { if (e.target) e.target.typed = false; }, true);
  // A kept node's own, when its copy has none: its key and the list it holds was filled (ctx.list), the keyboard
  // reached it (Show more), its tip is open.
  const OWN = ['data-key', 'data-filled', 'tabindex', 'aria-describedby'];
  const keyOf = (n) => (n.nodeType === 1 && n.dataset && n.dataset.key !== undefined ? n.dataset.key : null);
  const kindOf = (n) => (n.nodeType === 1 ? `${n.tagName}|${n.classList[0] || ''}|${(n.dataset && n.dataset.act) || ''}` : String(n.nodeType));
  function patch(box, fresh) {
    const nodes = fresh.filter((x) => x !== null && x !== undefined && x !== false && x !== '').map((x) => (typeof x === 'string' ? document.createTextNode(x) : x));
    const loose = nodes.filter((n) => n.nodeType === 1 && !n.isConnected);
    if (loose.length) { const at = h('div'); at.append(...loose); textParts(at, box.closest('#panel-metrics, #panel-cost')); }
    place(box, nodes, movable(box, nodes));
    return box;
  }
  // Copy live JS callbacks and state carried on a timeline node (trackDetail / trackShell) when morphing in place.
  function syncProps(o, f) {
    if (f.drawn !== undefined) o.drawn = f.drawn; else if (o.drawn !== undefined) delete o.drawn;
    if (f.retime !== undefined) o.retime = () => f.retime(o); else if (o.retime !== undefined) delete o.retime;
    if (f.redraw !== undefined) o.redraw = () => f.redraw(o); else if (o.redraw !== undefined) delete o.redraw;
  }
  // The row n (kept by ctx.list) shows its fresh copy f: its attributes, then its parts (patch).
  function patchRow(n, f) { attrs(n, f); syncProps(n, f); return patch(n, Array.from(f.childNodes)); }
  // n, on the page, shows f (patchRow) after its draw: a fold filled on its first open (trackShell). The parts that
  // hold n, n too, keep how they were drawn (made, by mark) with f in place of n, so a row kept by renew whose card did
  // not change stays as it is at the next redraw, with the focus in it.
  function refill(n, f) {
    remade(n, plain(n), plain(f));
    patchRow(n, f);
    if (typeof n.shell === 'string') n.shell = shellOf(n);
    return n;
  }
  // n, on the page, as edit changes it after its draw (a list opened with "N more", app-facts.js names): the parts that
  // hold n keep how they were drawn (made, by mark) with n as it is after edit, so a redraw that draws n the same way
  // keeps the part, and n, in place.
  function edited(n, edit) {
    const was = plain(n);
    edit();
    remade(n, was, plain(n));
    return n;
  }
  // The parts that hold n, n too, keep how they were drawn (made) with the markup now in place of was (refill, edited).
  function remade(n, was, now) {
    for (let x = n; x; x = x.parentElement) if (typeof x.made === 'string') x.made = x.made.replace(was, () => now);
  }
  // The keyed nodes of box that may move to another parent (key -> node): each key once in box and once in nodes. A key
  // twice on either side is matched only among its own siblings, so a key two lists share never takes a row of the other.
  function movable(box, nodes) {
    const once = (ns) => {
      const m = new Map();
      ns.forEach((n) => { if (n.nodeType === 1) [n, ...n.querySelectorAll('[data-key]')].forEach((x) => { const k = keyOf(x); if (k !== null) m.set(k, m.has(k) ? null : x); }); });
      return m;
    };
    const was = once(Array.from(box.childNodes)), now = once(nodes), pool = new Map();
    was.forEach((n, k) => { if (n && now.get(k)) pool.set(k, n); });
    return pool;
  }
  // f, a node put in anew (a list that was not there), takes for each keyed node in it the node of that key elsewhere in
  // the box (pool), made like it: the first check that fails moves into the new list as the node it was.
  function adopt(f, pool) {
    if (!pool.size || f.nodeType !== 1) return;
    Array.from(f.querySelectorAll('[data-key]')).forEach((x) => {
      const k = keyOf(x), o = pool.get(k);
      if (!o || !f.contains(x) || kindOf(o) !== kindOf(x) || o.contains(f)) return;
      pool.delete(k);
      if (morph(o, x, pool)) x.replaceWith(o);
    });
  }
  // The place in rest (box's children with no key, not taken yet) of the node f takes: of those of its kind, those with
  // f's tag and attributes (sameShell); of them the first equal to f (isEqualNode), else the first; else the first of
  // its kind. No node is drawn as text (outerHTML) to compare. So a line that stays as it was keeps its node when a
  // line before it leaves.
  const sameShell = (n, f) => (n.nodeType !== 1 ? n.nodeValue === f.nodeValue
    : n.tagName === f.tagName && n.attributes.length === f.attributes.length && Array.from(f.attributes).every(({ name, value }) => n.getAttribute(name) === value));
  function unkeyed(rest, f) {
    const of = [];
    rest.forEach((n, i) => { if (kindOf(n) === kindOf(f)) of.push(i); });
    if (of.length < 2) return of.length ? of[0] : -1;
    const shell = of.filter((i) => sameShell(rest[i], f)), same = shell.find((i) => rest[i].isEqualNode(f));
    return same !== undefined ? same : shell.length ? shell[0] : of[0];
  }
  // A help line the page puts in a panel (helpLines, parts/app-feed.js): not a node of the panel's own draw, so a list
  // (list, parts/app-text.js) or a draw in place (place) keeps it where it is and places its own nodes round it (#2012).
  function helpLine(n) { return n.nodeType === 1 && n.matches('.help-line[data-help]'); }
  // A help line the page put in box (helpLine) is not one of its old nodes: it stays where it is.
  function place(box, nodes, pool) {
    const old = Array.from(box.childNodes).filter((n) => !helpLine(n)), own = new Set(nodes.filter((n) => n.parentNode === box)), byKey = new Map(), rest = [], put = new Map();
    old.forEach((n) => { if (own.has(n)) return; const k = keyOf(n); if (k !== null) byKey.set(k, n); else rest.push(n); });
    const out = nodes.map((f) => {
      if (own.has(f)) return f;
      const k = keyOf(f), at = k === null ? unkeyed(rest, f) : -1;
      // A key not among box's children: its node elsewhere in the patched box, when the key is once on each side.
      const there = k !== null && !byKey.has(k) ? pool.get(k) : null;
      const o = k !== null ? byKey.get(k) || (there && !there.contains(box) ? there : null) : at >= 0 ? rest.splice(at, 1)[0] : null;
      if (k !== null) { byKey.delete(k); pool.delete(k); }
      if (o && kindOf(o) === kindOf(f) && morph(o, f, pool)) return o;
      if (o) put.set(o, f);
      adopt(f, pool);
      return f;
    });
    const kept = new Set(out);
    let focus = null, held = null;
    if (put.size) {
      for (const n of old) {
        if (!put.has(n)) continue;
        const found = heldFocus(n);
        if (found) { focus = n; held = found; break; }
      }
    }
    // A node that moved into another parent of the box (pool) is no longer box's to take out.
    old.forEach((n) => { if (!kept.has(n) && n.parentNode === box) n.remove(); });
    let at = box.firstChild;
    out.forEach((n) => { while (at && helpLine(at)) at = at.nextSibling; if (at === n) at = n.nextSibling; else box.insertBefore(n, at); });
    giveFocus(held, focus ? put.get(focus) : null);
  }
  // A node put out for its copy (place, renew) gives the focus it held to the node of the copy drawn as the focus is
  // (its tag, attributes and text: sameShell), the same one of those as it was in o, so a part the copy adds or leaves
  // out before it (a priority chip) moves nothing. A node drawn anew (a button whose words changed) is the node at its
  // place in the copy: the path of child places down from o, so a part before it that grew (a file list a fuller
  // snapshot adds) moves it not. Either is of its tag and not disabled; a field keeps its caret when the copy has the
  // same text. heldFocus(o): the focus in o (null when o holds none), read before o leaves the page; giveFocus(held, to):
  // given to its node in to, once to is on the page.
  function heldFocus(o) {
    const a = document.activeElement;
    return o.nodeType !== 1 || !a || !o.contains(a) ? null : focusAt(o, a);
  }
  function giveFocus(held, to) { if (held) held(to); }
  function focusAt(o, a) {
    const all = (n) => [n, ...n.querySelectorAll('*')], like = (n) => all(n).filter((x) => sameShell(x, a) && x.textContent === a.textContent);
    const where = [], nth = like(o).indexOf(a), caret = a.matches(TYPED) ? [a.value, a.selectionStart, a.selectionEnd] : null;
    for (let x = a; x !== o; x = x.parentElement) where.unshift(Array.prototype.indexOf.call(x.parentElement.children, x));
    return (to) => {
      if (a.isConnected && to && to.contains(a)) { if (document.activeElement !== a && !a.disabled) DASH_FOCUS.focusQuiet(a); return; }
      const b = !to || to.nodeType !== 1 ? null : like(to)[nth] || where.reduce((n, i) => (n ? n.children[i] : null), to);
      if (!b || b.tagName !== a.tagName || b.disabled || typeof b.focus !== 'function') return;
      DASH_FOCUS.focusQuiet(b);
      if (caret && b.matches(TYPED) && b.value === caret[0] && caret[1] !== null) b.setSelectionRange(caret[1], caret[2]);
    };
  }
  // o is made like f; false when f is to be put in its place. Kept as it is: a button its first click armed (ctx.twice:
  // the second click acts) while f arms the same (data-arm),the field that has the focus and that the owner typed in (typed: a key typed stays; its
  // handler reads the panel's state, never its own draw's), and a control drawn the same (sameControl: it takes the
  // handlers of the draw now, carry). Put in: every other control (a button, a checkbox, a field not typed in, with the
  // focus too: it shows the new draw's value or words; the focus and the caret go to it), a figure that counts to its new value
  // (ctx.number: it counts on f), a Show more box made anew (ctx.more: its buttons page the items of its own draw, into
  // the list beside it; a box a panel keeps is passed to ctx.more as kept, and is the node itself), and an output box
  // with another text (ctx.output: the box stays while its text is the same; the new box is open when the old one of
  // the same card was). A fold's open state is the owner's.
  function morph(o, f, pool) {
    if (o === f) return true;
    if (o.nodeType !== 1) { if (o.nodeValue !== f.nodeValue) o.nodeValue = f.nodeValue; return true; }
    // An armed button stays only while the draw now arms the same thing (data-arm, where it has one): one of another
    // project in the same place is put in, so a second click never acts on the first.
    if (o.hasAttribute('data-armed') && o.getAttribute('data-arm') === f.getAttribute('data-arm')) { if (o.disabled !== f.disabled) o.disabled = f.disabled; return true; }
    if (o.matches(CONTROLS_NOW)) {
      if (sameControl(o, f)) { carry(o, f); return true; }
      return o.matches(TYPED) && o.typed === true && o === document.activeElement;
    }
    if (f.tweening || typeof f.go === 'function') return false;
    if (o.outputText !== undefined || f.outputText !== undefined) {
      if (o.outputText === f.outputText) return true;
      f.open = o.open && o.dataset.card === f.dataset.card;
      return false;
    }
    attrs(o, f);
    syncProps(o, f);
    place(o, Array.from(f.childNodes), pool);
    return true;
  }
  function attrs(o, f) {
    const fold = o.tagName === 'DETAILS', mine = (name) => (fold && name === 'open') || (OWN.includes(name) && !f.hasAttribute(name));
    Array.from(o.attributes).forEach(({ name }) => { if (!mine(name) && !f.hasAttribute(name)) o.removeAttribute(name); });
    Array.from(f.attributes).forEach(({ name, value }) => { if (!(fold && name === 'open') && o.getAttribute(name) !== value) o.setAttribute(name, value); });
  }
  // Setters that write only a value that differs, as attrs() does for a patched tree: a panel's refresh (ctx.setText,
  // ctx.setAttr) and the Board's own draws (the panel frame, the tabs, the head line, the step track, a tip) write
  // through them, so a refresh with the same value leaves the node, its selection and its tip as they are; each write,
  // of the same value too, makes the browser work out that part's style again (#1972). setText: the node's text.
  // setAttr: one attribute, taken off with null or undefined. setHidden: hidden when on is true, else shown. setStyle:
  // one style property, '' (or null) takes it off. setData: one dataset key, taken off with null or undefined.
  // Text as formatted text (#74), for panels as ctx.md: the Tests tab's judge and explain texts and Debug report, and
  // Landed today's Card text. Paragraphs, headings ("# " to "###### ", drawn as .board-head), **bold**, `code`, lists
  // ("- ", "* ", "1. ") and ``` code blocks (codeBox, app-format.js: numbered lines, Wrap and Copy, titled with the
  // block's language). It builds nodes and never sets HTML from the text: any other markup shows as typed. A tag in
  // the text is a chip as tagged draws it: [likely] and [uncertain] anywhere, an [E<n>] or [P<n>] at the start of a
  // line or item (lead: s starts one) only.
  function inline(s, lead = true) {
    const out = [], re = /\*\*(\S(?:[^*\n]*?\S)?)\*\*|`([^`\n]+)`/g;
    const text = (from, to) => tagged(s.slice(from, to), lead && from === 0, (t) => out.push(document.createTextNode(t)), (c) => out.push(c));
    let at = 0, m;
    while ((m = re.exec(s))) {
      if (m.index > at) text(at, m.index);
      if (m[1] !== undefined) { const b = h('strong'); b.append(...inline(m[1], lead && m.index === 0)); out.push(b); } else out.push(h('code', null, m[2]));
      at = re.lastIndex;
    }
    if (at < s.length) text(at, s.length);
    return out;
  }
  function md(text) {
    const el = h('div', 'tests-md'), lines = String(text).replace(/\r\n?/g, '\n').split('\n');
    let para = [], ul = null;
    const flush = () => {
      if (!para.length) return;
      const p = h('p');
      para.forEach((l, i) => { if (i) p.append(h('br')); p.append(...inline(l)); });
      el.append(p); para = [];
    };
    for (let i = 0; i < lines.length; i += 1) {
      const l = lines[i], item = /^\s*([-*]|(\d{1,4})[.)])\s+(.*)$/.exec(l), head = /^#{1,6} (.*)$/.exec(l);
      if (/^\s*```/.test(l)) {
        flush(); ul = null;
        const code = [], lang = /^\s*```\s*(\S*)/.exec(l)[1];
        for (i += 1; i < lines.length && !/^\s*```/.test(lines[i]); i += 1) code.push(lines[i]);
        el.append(codeBox(code.join('\n'), lang));
      } else if (head) {
        flush(); ul = null;
        // One span: .board-head is a flex row, and each text and code node of the heading would be a flex item of its own.
        const p = h('p', 'board-head'), s = h('span'); s.append(...inline(head[1].trim())); p.append(s); el.append(p);
      } else if (item) {
        flush();
        const kind = item[2] === undefined ? 'ul' : 'ol';
        if (!ul || ul.tagName.toLowerCase() !== kind) {
          ul = h(kind); el.append(ul);
          if (kind === 'ol' && Number(item[2]) !== 1) ul.start = Number(item[2]);
        }
        const li = h('li'); li.append(...inline(item[3])); ul.append(li);
      } else if (!l.trim()) { flush(); ul = null; } else if (ul && /^\s+\S/.test(l)) {
        ul.lastChild.append(document.createTextNode(' '), ...inline(l.trim()));  // a list item's next line
      } else { ul = null; para.push(l.trim()); }
    }
    flush();
    return el;
  }
  function setText(node, s) { const t = String(s ?? ''); if (node.textContent !== t) node.textContent = t; }
  function setAttr(node, k, v) {
    if (v === null || v === undefined) { if (node.hasAttribute(k)) node.removeAttribute(k); return; }
    const t = String(v);
    if (node.getAttribute(k) !== t) node.setAttribute(k, t);
  }
  function setHidden(node, on) { if (node.hidden !== Boolean(on)) node.hidden = Boolean(on); }
  function setStyle(node, k, v) { const t = String(v ?? ''); if (node.style[k] !== t) node.style[k] = t; }
  function setData(node, k, v) {
    if (v === null || v === undefined) { if (k in node.dataset) delete node.dataset[k]; return; }
    const t = String(v);
    if (node.dataset[k] !== t) node.dataset[k] = t;
  }
  const WAIT_TEXT = 'Wait: the build machine did not answer the last change yet.';
  // A change refused while another is out (panels/board.js, panels/rules.js): wait() keeps the shown line's Undo and
  // remembers the text that was there (was); clearWait(repo) puts them back once nothing is out for repo, or clears the
  // line with clear(where) when there was no Undo.
  function waitLine(S, say, clear) {
    const wait = (repo = S.d && S.d.repo) => {
      const same = S.said && S.said.where === S.from;
      const u = same ? S.said.undo : null, was = same ? (S.said.waiting ? S.said.was : S.said.text) : '';
      const prev = S.said;
      say(WAIT_TEXT, u, S.from, u ? S.said.repo : repo);
      if (S.said !== prev) Object.assign(S.said, { waiting: repo, was });
      return Promise.resolve(false);
    };
    const clearWait = (repo) => {
      if (!S.said || S.said.waiting !== repo || S.out.has(repo) || window.DASH_APP.control.out(repo)) return;
      const { undo, was, where, repo: r } = S.said;
      if (undo) say(was || '', undo, where, r);
      else { S.said = null; clear(where); }
    };
    return { wait, clearWait };
  }
  waitLine.text = WAIT_TEXT;
  window.DASH_APP.waitLine = waitLine;
  // Shared missing-Tests-model message (panels/tests.js, parts/heals-patterns.js): lives in app-parts.js (required by
  // boot.js) so Code Audits never shows undefined if panels/tests.js fails to load.
  window.DASH_APP.noTestsModel = 'Set the Tests model first.';
  // Shared spend split tooltip text (head.js, Pulse, Machine, Belt, Cost).
  function costSplitText(parts, ctx) {
    if (!Array.isArray(parts) || !parts.length) return null;
    const finite = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
    const plural = (k, one, many) => `${k} ${k === 1 ? one : many}`;
    const fmt = (ctx && typeof ctx.money === 'function' ? ctx.money : window.DASH_APP.money);
    const shown = parts.filter((p) => p && typeof p.name === 'string' && ((finite(p.usd) !== null && p.usd > 0) || p.leftOut > 0 || p.partial));
    if (!shown.length) return null;
    return shown.map((p) => {
      const amt = finite(p.usd) !== null ? fmt(p.usd, Boolean(p.estimate)) : 'no price';
      const gap = p.leftOut > 0 ? ` (${plural(p.leftOut, 'call has', 'calls have')} no price)` : p.partial ? ' (incomplete)' : '';
      return `${p.name} ${amt}${gap}`;
    }).join(' · ');
  }
  window.DASH_APP.costSplitText = costSplitText;
  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    return { md, textParts, findingTitle, tagged, markChips, levelChip, earlierLine, marked, renew, patch, patchRow, refill, edited, carry, helpLine, setText, setAttr, setHidden, setStyle, setData };
  });
})();
