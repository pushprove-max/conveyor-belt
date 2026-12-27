// SPDX-License-Identifier: Apache-2.0
// The Board's shared formatters for rich text (Control Tower v2, issue 2777), added to the text parts every panel
// shares (window.DASH_APP.text, findingText in app-text.js): a terminal output box (termBox), a code block with line
// numbers (codeBox, for ctx.md), a side-by-side diff (sideDiff, its rows aligned by alignLines), a unified diff
// (unifiedDiff), a finding's title (titleEl) and a finding card (findingCard, which the Declined panel's findingEl
// draws). Each builds nodes and sets only text (textContent), class names and data attributes: no HTML from the text
// and no inline style, so the page's CSP holds. Their look is ct-shell.css's. Part of app.js, which hands it `app`
// as it loads (DASH_APP.core); boot.js loads it after app-parts.js.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, copyActs, FAILLINE, findingTitle, foldLines, h, shownLine;
  const bindNames = () => ({ copyActs, FAILLINE, findingTitle, foldLines, h, shownLine } = app);
  // The shared text parts, read at each call: a test or a panel that wraps one of them (DASH_APP.text.fill) is used.
  const T = () => app.findingText;
  // A count of lines: "1 line", "3 lines".
  const linesSaid = (n) => `${n} ${n === 1 ? 'line' : 'lines'}`;

  // ---- a box's head: its title, what it holds, Wrap and Copy ----
  // Wrap: the body's long lines wrap (class wrap) or scroll sideways; the button says what a press does next.
  function wrapButton(body, on) {
    const b = h('button', 'btn btn-quiet term-wrap');
    b.type = 'button';
    const show = (wrap) => { body.classList.toggle('wrap', wrap); b.textContent = wrap ? 'No wrap' : 'Wrap'; b.setAttribute('aria-pressed', String(wrap)); };
    b.addEventListener('click', () => show(!body.classList.contains('wrap')));
    show(Boolean(on));
    return b;
  }
  // The head of a box: title, what it holds (meta), then Wrap (for body) and Copy (copyActs: text as is).
  function boxHead(title, meta, body, text, wrap) {
    const head = h('div', 'term-head'), said = h('div', 'term-said'), acts = copyActs(text, 'Copy');
    said.append(h('span', 'term-title', title), h('span', 'term-meta', meta));
    acts.prepend(wrapButton(body, wrap));
    head.append(said, acts);
    return head;
  }

  // ---- a terminal output box ----
  // A failure line of a terminal box: one the output box counts (FAILLINE), or one the mockup's terminal counts too (a
  // test's AssertionError, a refused connection, fatal, panic, a non-zero exit code).
  const TERM_FAIL_RE = /\b(?:AssertionError|refused|fatal|panic|exit code [1-9])\b/;
  const failLine = (s) => FAILLINE.test(s) || TERM_FAIL_RE.test(s);
  // A line's tone, as the mockup gives it: a failure (failLine), a pass, a warning, or a command, comment or diff
  // marker drawn dim.
  function lineTone(s) {
    if (failLine(s)) return 'err';
    if (/\b(?:PASS|OK|passed|succeeded|clean)\b|✓/.test(s)) return 'ok';
    if (/\b(?:WARN|WARNING|flaky|retry|timeout|stale)\b/i.test(s)) return 'warn';
    return /^\s*(?:#|\$|---|@@)/.test(s) ? 'dim' : '';
  }
  // One folded line ({text, n}, foldLines) as a row: its number, its text as fill draws it (code spans, chips), and ×N.
  function termLine(x, n) {
    const tone = lineTone(x.text), row = h('div', tone ? `t-line ${tone}` : 't-line'), txt = h('span', 't-txt');
    T().fill(txt, x.text, null, new Set(), 'term');
    if (x.n > 1) txt.append(h('span', 't-times', ` ×${x.n}`));
    row.append(h('span', 't-ln', String(n)), txt);
    return row;
  }
  // The most failure lines listed above the output; the rest are counted.
  const FAILS_SHOWN = 5;
  function termFails(fails) {
    const box = h('div', 'term-fails'), list = h('ul', 'term-fails-list');
    list.append(...fails.slice(0, FAILS_SHOWN).map((x) => h('li', null, shownLine(x))));
    const more = fails.length - FAILS_SHOWN;
    if (more > 0) list.append(h('li', 'term-fails-more', `+${more} more ${more === 1 ? 'failure' : 'failures'}`));
    box.append(h('div', 'term-fails-head', `${fails.length} ${fails.length === 1 ? 'failure' : 'failures'}`), list);
    return box;
  }
  // A command's or a test's output as the mockup's terminal box: a path to the card's folder (card) cut to ".", equal
  // lines in a row one line with ×N (foldLines, as the output box folds them), the count of failure lines and the first
  // of them on top, then one numbered row a line. Copy gives the text as it came: its paths and each repeat kept.
  // was: the box this one replaces in a redraw: its Wrap and the scroll of its lines stay as the reader set them (the
  // scroll is put back once the new box is in the page, as a box out of the page has none).
  function termBox(text, { title = 'Output', card = '', was = null } = {}) {
    const raw = String(text ?? ''), folded = foldLines(raw, card), body = h('div', 't-body term-body');
    const all = raw.replace(/\s+$/, '').split('\n').length, fails = folded.filter((x) => failLine(x.text));
    folded.forEach((x, i) => body.append(termLine(x, i + 1)));
    const meta = folded.length === all ? linesSaid(all) : `${linesSaid(folded.length)} (${all} raw)`;
    const old = was ? was.querySelector(':scope > .term-body') : null, wrap = Boolean(old && old.classList.contains('wrap'));
    const box = h('div', 'term-box');
    box.append(boxHead(title, meta, body, raw, wrap), ...(fails.length ? [termFails(fails)] : []), body);
    const top = old ? old.scrollTop : 0;
    if (top > 0) Promise.resolve().then(() => { if (body.isConnected) body.scrollTop = top; });
    return box;
  }
  // A code block (ctx.md's ``` block) with a numbered line each: the numbers are each line's data-n, drawn by CSS, so
  // the code element's text, a selection and Copy are the code alone. title: the block's language, or "code".
  function codeBox(code, title) {
    const text = String(code ?? ''), pre = h('pre', 'tests-md-code code-lines term-body'), c = h('code');
    text.split('\n').forEach((l, i) => {
      if (i) c.append('\n');
      const line = h('span', 'code-line', l);
      line.dataset.n = String(i + 1);
      c.append(line);
    });
    pre.append(c);
    const box = h('div', 'term-box code-box');
    box.append(boxHead(title || 'code', linesSaid(text.split('\n').length), pre, text, false), pre);
    return box;
  }

  // ---- diffs ----
  // The most cells (lines of one side times lines of the other) alignLines matches line by line; a larger pair is
  // put side by side line for line, so a long text does not stall the page.
  const ALIGN_MAX = 1000000;
  // Lines of two texts as rows side by side, each {left, right, kind}: left and right are {n, text} (n from 1) or null
  // for no line on that side. kind: same (the line is on both sides), del (left only), add (right only) or change (a
  // left line and a right line where the other had other lines). The rows keep each side's order and every line once.
  function alignLines(a, b) {
    if (a.length * b.length > ALIGN_MAX) return Array.from({ length: Math.max(a.length, b.length) }, (_, i) => rowOf(a, b, i, i, a[i] === b[i]));
    const t = Array.from({ length: a.length + 1 }, () => new Uint32Array(b.length + 1));
    for (let i = a.length - 1; i >= 0; i -= 1) {
      for (let j = b.length - 1; j >= 0; j -= 1) t[i][j] = a[i] === b[j] ? t[i + 1][j + 1] + 1 : Math.max(t[i + 1][j], t[i][j + 1]);
    }
    const rows = [], dels = [], adds = [];
    // The lines taken out and put in since the last same line, paired in order: a pair is one change row.
    const flush = () => {
      for (let k = 0; k < Math.max(dels.length, adds.length); k += 1) rows.push(rowOf(a, b, dels[k] ?? -1, adds[k] ?? -1, false));
      dels.length = 0; adds.length = 0;
    };
    let i = 0, j = 0;
    while (i < a.length || j < b.length) {
      if (i < a.length && j < b.length && a[i] === b[j]) { flush(); rows.push(rowOf(a, b, i, j, true)); i += 1; j += 1; } else if (j >= b.length || (i < a.length && t[i + 1][j] >= t[i][j + 1])) { dels.push(i); i += 1; } else { adds.push(j); j += 1; }
    }
    flush();
    return rows;
  }
  // The row of line i of a and line j of b (an index out of range: no line on that side); same: the two are one line.
  function rowOf(a, b, i, j, same) {
    const left = i >= 0 && i < a.length ? { n: i + 1, text: a[i] } : null, right = j >= 0 && j < b.length ? { n: j + 1, text: b[j] } : null;
    return { left, right, kind: same ? 'same' : left && right ? 'change' : left ? 'del' : 'add' };
  }
  // A diff pane's head: its title and Copy of text.
  function paneHead(title, text, copy) {
    const head = h('div', 'diff-pane-head');
    head.append(h('span', 'diff-pane-title', title), copyActs(text, copy));
    return head;
  }
  // A diff pane: its head and its body.
  function diffPane(title, text, body, copy) {
    const pane = h('div', 'diff-pane');
    pane.append(paneHead(title, text, copy), body);
    return pane;
  }
  // One side of an aligned row: its line number and text, or an empty row (d-gap) where that side has no line. The
  // text is drawn as the shared text parts draw it (DASH_APP.text.fill): text in backticks is a code span.
  function sideRow(line, cls, side) {
    const row = h('div', line ? `d-row ${cls}` : 'd-row d-gap');
    row.dataset.side = side;
    row.append(h('span', 'd-n', line ? String(line.n) : ''), line ? T().fill(h('span', 'd-txt'), line.text, null, new Set(), 'd-txt') : h('span', 'd-txt', ''));
    return row;
  }
  const LEFT = { same: 'd-ctx', del: 'd-del', change: 'd-del', add: 'd-del' }, RIGHT = { same: 'd-ctx', add: 'd-add', change: 'd-add', del: 'd-add' };
  // Two texts side by side (an issue's body at the owner's yes and now), as one grid of two columns (ct-shell.css): the
  // two heads, then row k of alignLines as its left cell and its right cell, one grid row. A grid row is as tall as its
  // taller cell, so a line on both sides stays on one height when the other side's line above it wraps, and a line on
  // one side only faces an empty row.
  function sideDiff(leftTitle, leftText, rightTitle, rightText) {
    const l = String(leftText ?? ''), r = String(rightText ?? ''), rows = alignLines(l.split('\n'), r.split('\n'));
    const split = h('div', 'diff-split');
    split.append(paneHead(leftTitle, l, 'Copy'), paneHead(rightTitle, r, 'Copy'));
    split.append(...rows.flatMap((x) => [sideRow(x.left, LEFT[x.kind], 'left'), sideRow(x.right, RIGHT[x.kind], 'right')]));
    return split;
  }
  // A unified diff: a hunk line (@@) cyan, a line put in (+) green, one taken out (-) red, the file lines (+++, ---)
  // and the rest as context; Copy diff gives the text as is.
  function unifiedDiff(text, title = 'Patch diff') {
    const s = String(text ?? ''), body = h('div', 'diff-pane-body');
    const kind = (l) => (l.startsWith('@@') ? 'd-hunk' : l.startsWith('+') && !l.startsWith('+++') ? 'd-add' : l.startsWith('-') && !l.startsWith('---') ? 'd-del' : 'd-ctx');
    body.append(...s.split('\n').map((l) => h('span', `d-row ${kind(l)}`, l)));
    return diffPane(title, s, body, 'Copy diff');
  }

  // ---- findings ----
  // A finding's title ("[P1] [E2] path:line The sentence."): its level as a chip, each [E<n>] a chip, its sentence,
  // and its place as a code span linked to that line in the repository repoUrl (none: no link), as a card's title is
  // drawn (findingTitle, app-parts.js). Any other text is drawn as fill draws it.
  function titleEl(text, repoUrl, known) {
    const el = T().fill(h('span', 'finding-title'), String(text ?? ''), repoUrl || null, known || new Set(), 'title');
    findingTitle(el);
    return el;
  }
  // A finding as "[P<n>] <file>[:<line>] <claim>. <more> Proof: <proof>" (HEAD_RE): its level badge and IDs, its place
  // linked to that line (codeEl, class `${cls}-at`), then lines(place) when given and the place has a line (a
  // "Reviewed lines" fold: reviewedLines and lined in app-text.js), the claim in bold, the rest, and the proof under its label. The place can be a file
  // with no line ("[P2] lib/a.sh <claim>"): a path whose last part has an extension (PLACE, app-text.js). Set when the
  // part loads, from app-text.js's PLACE.
  let HEAD_RE = null;
  const LEVELS = new Set(['0', '1', '2', '3']);
  function findingHead(m, repoUrl, known, cls) {
    const head = h('div', `${cls}-head`), badge = h('span', `${cls}-level`, m[1]);
    badge.dataset.level = LEVELS.has(m[2]) ? `P${m[2]}` : 'none';
    head.append(badge, m[3]);
    // A review's id for the finding ("[E1]", "[F2]") and the "[cleanup]" mark: each [E<n>] a chip, the rest as written.
    if (m[4]) {
      const ids = h('span', `${cls}-ids`);
      T().tagged(m[4], true, (t) => ids.append(t), (c) => ids.append(c));
      head.append(ids);
    }
    head.append(T().codeEl(repoUrl, m[5], known, `${cls}-at`).el, m[6]);
    return head;
  }
  // The card: a box of class finding-card. cls: the prefix of its parts' classes and of fill's (the Declined panel's
  // is "declined"). A text of another shape is drawn as its sentences. The text drawn is the finding without its backticks.
  function findingCard(text, repoUrl, known, cls, lines) {
    const box = h('div', 'finding-card'), fill = (el, s) => T().fill(el, s, repoUrl, known, cls);
    const m = HEAD_RE.exec(String(text ?? ''));
    if (!m) { fill(box, String(text ?? '')); return box; }
    box.append(findingHead(m, repoUrl, known, cls));
    if (typeof lines === 'function' && T().lined(m[5])) box.append(lines(m[5]));
    // "Proof:" outside backticks splits the claim (and what follows it) from the proof.
    const rest = m[7], { at: cut, label } = T().proofAt(rest);
    const said = cut < 0 ? rest : rest.slice(0, cut), proof = cut < 0 ? '' : rest.slice(cut + label.length);
    const claim = T().firstRaw(said);  // the first sentence, its space kept, never split inside a code span
    if (claim) box.append(fill(h('strong', `${cls}-claim finding-claim`), claim));
    if (said.length > claim.length) box.append(fill(h('div', `${cls}-more`), said.slice(claim.length)));
    if (cut >= 0) {
      const p = h('div', `${cls}-proof finding-sub proof`);
      p.append(h('span', `${cls}-proof-label finding-label`, label));
      box.append(fill(p, proof));
    }
    return box;
  }

  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    HEAD_RE = new RegExp(String.raw`^(\[P([0-9])\])(\s+|(?=\[))((?:\[(?:[A-Za-z]+[0-9]+|cleanup|visible-unapproved)\]\s*)*)(${app.findingText.PLACE})(\s+)([\s\S]*)$`);
    Object.assign(app.findingText, { termBox, codeBox, alignLines, sideDiff, unifiedDiff, titleEl, findingCard });
    return { codeBox };
  });
})();
