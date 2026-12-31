// SPDX-License-Identifier: Apache-2.0
// The Plan document as Markdown: headings of level 1 to 6, paragraphs, blockquotes,
// bold, italic, strikethrough, code spans, fenced code blocks, bullet, task and numbered lists with 1 level inside
// them, tables with a header row in a scroll wrapper, and rules. A link shows as its text and its address in brackets,
// and is not a link. Every node is made
// by h() (createElement and textContent) or is a text node: no text of the answer is set as HTML, so a line of HTML
// shows as text. The blocks the engine saves from an answer (a decision, the plan, the issues, and its line of a mockup
// saved) show as one line each, with a button when a destination is supplied (blockEl()). It loads before plan-file.js
// (panels/index.js DASH_PARTS), which reads window.PLAN_MD at each draw.
(() => {
  'use strict';
  const MAX = 200000;  // a longer answer is drawn as plain text, with its line breaks
  // An opener of backticks has no backtick after them, as the engine reads one (pylib/fences.py): "```x```" is a code
  // span. Bug: such a line in a list item opened a block that swallowed a saved decision under it.
  const FENCE = /^ {0,3}(`{3,}(?=[^`]*$)|~{3,})/;
  const BLOCK = /^ {0,3}```(decision|plan|issues)[ \t]*$/;  // a block the engine reads (jq/plandecision.jq fenceblocks)
  const MOCKUP = /^\[mockup (v[1-9]\d*) saved\]$/;  // the engine's line of a mockup saved (lib/planrun.sh planmocksave())
  // A line that the engine's fence reader (pylib/fences.py, its loose read) may read in another way than this part:
  // after its indent and list markers, a fence (also in a quote, where the engine reads none); or a tab in its indent.
  const ODD = /^ *\t|^[ \t]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)*(?:>[ \t]?)*(?:`{3,}[^`]*$|~{3})/;
  // After its indent and list markers, the start of an HTML block, in which the engine reads no fence (group 1: from
  // its <); SHUT: one that runs to an end mark of its own (a comment, <?, <!X, <![CDATA[, script, pre, style,
  // textarea), past blank lines. Its tag name ends at a space, a tab, ">" or the line's end (fences.py HEND). Bug: it
  // ended at any character that is not a letter, so "<pre-box ...>" read as a pre block and its line could end it.
  const HTMLAT = /^[ \t]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)*(<(?:[!?]|\/?[A-Za-z]).*)$/;
  const SHUT = /^<(?:[!?]|\/?(?:script|pre|style|textarea)(?:[ \t>]|$))/i;
  // The end mark of a SHUT block, by its start (pylib/fences.py HEND): [start, end].
  const SHUTEND = [[/^<\/?(?:script|pre|style|textarea)(?:[ \t>]|$)/i, /<\/(?:script|pre|style|textarea)>/i], [/^<!--/, /-->/],
    [/^<\?/, /\?>/], [/^<!\[CDATA\[/, /\]\]>/], [/^<!/, />/]];
  // Whether lines[n] is ODD, or starts an HTML block that may hold a line this part reads as a fence: one of SHUT that
  // its line does not end, or one with three backticks or tildes on a line from it up to where the engine ends it: the
  // next blank line, or, after list markers, a line indented less than the item's text (its <). Bugs: the dedent did
  // not end it, so a decision fence at the margin under `- <details>` showed as code, though the engine saved it; a SHUT
  // block that ends on its line ("<!-- end -->") was odd, so a decision after it showed as code.
  function odd(lines, n) {
    if (ODD.test(lines[n])) return true;
    const m = HTMLAT.exec(lines[n]);
    if (!m) return false;
    if (SHUT.test(m[1])) {
      const [s, e] = SHUTEND.find(([a]) => a.test(m[1]));
      return !e.test(m[1].slice(s.exec(m[1])[0].length));
    }
    const at = ITEM.test(lines[n]) ? lines[n].length - m[1].length : 0;
    for (let k = n; k < lines.length && lines[k].trim() && (k === n || ind(lines[k]) >= at); k++) if (/`{3}|~{3}/.test(lines[k])) return true;
    return false;
  }
  const HEAD = /^ {0,3}(#{1,6})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$/;
  const RULE = /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/;
  const QUOTE = /^ {0,3}>[ \t]?(.*)$/;
  const ITEM = /^( *)([-*+]|\d{1,9}[.)])[ \t]+(.*)$/;
  const TASK = /^\[([ xX])\](?:[ \t]+|$)/;
  const SEP = /^ *\|? *:?-+:? *(?:\| *:?-+:? *)*\|? *$/;
  // A line that opens or closes an HTML tag, or a comment, a declaration (<!DOCTYPE ...>), a CDATA section or a
  // processing instruction (<?xml ...?>): a block of its own, drawn as written.
  const HTML = /^ {0,3}(?:<\/?[A-Za-z][A-Za-z0-9-]*(?:[\s/>]|$)|<!--|<![A-Za-z]|<!\[CDATA\[|<\?)/;
  // Code span (the shared text parts' CODE, DASH_APP.text in parts/app-text.js, as its groups 1 and 2); bold (** or
  // __, a __ not inside a word, path or dunder filename); italic (* or _, an _ not inside a word, path, dunder or __);
  // link [text](address); strikethrough (~~text~~, not 3+ tildes). Made at the first draw, when app-text.js is in.
  let INLINE = null;
  const inlineRe = () => INLINE || (INLINE = new RegExp(`${window.DASH_APP.text.CODE.source}|\\*\\*(\\S(?:[\\s\\S]*?\\S)?)\\*\\*|(?<![\\w/\\\\.])__(\\S(?:(?:(?!__)[\\s\\S])*?\\S)?)__(?![\\w/\\\\]|\\.\\w)|\\*(\\S(?:[^*]*?\\S)?)\\*|(?<![\\w/\\\\.])_([^\\s_](?:[^_]*?[^\\s_])?)_(?![\\w/\\\\]|\\.\\w)|\\[([^\\]\\n]+)\\]\\(([^)\\s]+)\\)|(?<!~)~~(?!~)(\\S(?:(?:(?!~~)[\\s\\S])*?\\S)?)(?<!~)~~(?!~)`, 'g'));

  // Text s into node: its code spans, bold, italic, strikethrough and links as elements, the rest as text nodes.
  function inline(h, node, s) {
    let at = 0;
    for (const m of s.matchAll(inlineRe())) {
      if (m.index > at) node.append(s.slice(at, m.index));
      if (m[2] !== undefined) node.append(h('code', 'why-code', window.DASH_APP.text.unpad(m[2])));
      else if (m[3] !== undefined || m[4] !== undefined) node.append(inline(h, h('strong'), m[3] ?? m[4]));
      else if (m[5] !== undefined || m[6] !== undefined) node.append(inline(h, h('em'), m[5] ?? m[6]));
      else if (m[7] !== undefined) { inline(h, node, m[7]); node.append(` (${m[8]})`); }
      else node.append(inline(h, h('del'), m[9]));
      at = m.index + m[0].length;
    }
    if (at < s.length) node.append(s.slice(at));
    return node;
  }
  // The cells of a table row: the text between its bars (\| is a bar in a cell), with no outer bar.
  const cells = (line) => line.trim().replace(/^\|/, '').replace(/(?<!\\)\|$/, '').split(/(?<!\\)\|/).map((c) => c.trim().replace(/\\\|/g, '|'));
  const isTable = (lines, i) => lines[i].includes('|') && i + 1 < lines.length && SEP.test(lines[i + 1])
    && lines[i + 1].includes('|') && cells(lines[i + 1]).length === cells(lines[i]).length;
  // Whether lines[i] starts a block other than a table; starts() also counts a table's header row.
  const opens = (lines, i) => FENCE.test(lines[i]) || HEAD.test(lines[i]) || RULE.test(lines[i]) || QUOTE.test(lines[i]) || ITEM.test(lines[i]) || HTML.test(lines[i]);
  const starts = (lines, i) => opens(lines, i) || isTable(lines, i);

  // The end of the fenced block at lines[i] (FENCE matched): [index of the closing fence or lines.length, whether a
  // fence closes it].
  function fenceEnd(lines, i) {
    const mark = FENCE.exec(lines[i])[1], close = new RegExp(`^ {0,3}${mark[0] === '`' ? '`' : '~'}{${mark.length},}[ \\t]*$`);
    let j = i + 1;
    while (j < lines.length && !close.test(lines[j])) j++;
    return [j, j < lines.length];
  }
  // The fenced block at lines[i]: [pre, the line after its closing fence (or the end, when none closes it), whether a
  // fence closes it].
  function fence(h, lines, i) {
    const [j, closed] = fenceEnd(lines, i);
    const pre = h('pre', 'plan-md-pre');
    pre.append(h('code', null, lines.slice(i + 1, j).join('\n')));
    return [pre, Math.min(j + 1, lines.length), closed];
  }
  function table(h, lines, i) {
    const head = cells(lines[i]), t = h('table', 'cmp-table'), thead = h('thead'), tbody = h('tbody'), hr = h('tr');
    head.forEach((c) => hr.append(inline(h, h('th'), c)));
    thead.append(hr);
    let j = i + 2;
    // A row holds a bar; a line that starts another block (a heading "## A | B") ends the table, as does the header of
    // a wider table. Short rows take empty cells, even when the next row holds only dashes.
    const ends = (k) => opens(lines, k) || (isTable(lines, k) && cells(lines[k]).length > head.length);
    for (; j < lines.length && lines[j].trim() && lines[j].includes('|') && !ends(j); j++) {
      const row = cells(lines[j]), tr = h('tr');
      head.forEach((_, k) => tr.append(inline(h, h('td'), row[k] ?? '')));
      tbody.append(tr);
    }
    t.append(thead, tbody);
    const wrap = h('div', 'plan-md-table-wrap');
    wrap.append(t);
    return [wrap, j];
  }
  const listEl = (h, ordered, first) => {
    const l = h(ordered ? 'ol' : 'ul');
    if (ordered && first !== 1) l.start = first;
    return l;
  };
  // An item of parts: its lines of text (strings, joined with line breaks) and its blocks (elements), in order.
  // An unordered item starting with "[ ]", "[x]" or "[X]" renders a disabled visual checkbox indicator.
  function itemEl(h, parts, ordered) {
    const task = !ordered && typeof parts[0] === 'string' ? TASK.exec(parts[0]) : null;
    const li = h('li', task ? 'plan-md-task' : null);
    if (task) {
      const box = h('input', 'plan-md-check');
      box.type = 'checkbox';
      box.checked = task[1] !== ' ';
      box.disabled = true;
      li.append(box);
    }
    let t = [], first = true;
    const flush = () => {
      if (!t.length) return;
      const rest = first && task ? t[0].slice(task[0].length) : null;
      const s = (rest === null ? t : rest ? [rest, ...t.slice(1)] : t.slice(1)).join('\n');
      if (s) inline(h, li, s);
      t = [];
      first = false;
    };
    parts.forEach((x) => { if (typeof x === 'string') t.push(x); else { flush(); li.append(x); first = false; } });
    flush();
    return li;
  }
  // Line lines[j], indented under item it ({text, col: the column of its text}), added to it: as text, or, when it
  // opens a fence at col or further in, the block (blockEl()) of it and the lines after it that are blank or indented
  // to col. Gives the count of lines it took.
  const ind = (x) => /^ */.exec(x)[0].length;
  // The column of the text of item m (ITEM's match), as the engine reads it (pylib/fences.py item()): after its marker
  // and the columns of the gap after it (a tab to the next multiple of four), or after its marker and one column when
  // five or more follow (an indented code block). Bugs: all five counted, so a fence indented six spaces under
  // "-     Example" showed as a saved block; then a tab counted one column, so "- \t  Example" did the same.
  const gapOf = (m) => {
    const at = m[1].length + m[2].length;
    let v = at;
    for (const ch of m[0].slice(at, m[0].length - m[3].length)) v = ch === '\t' ? v + 4 - (v % 4) : v + 1;
    return v - at;
  };
  const colOf = (m) => m[1].length + m[2].length + (gapOf(m) > 4 ? 1 : gapOf(m));
  // Whether ITEM's match m starts no list on a line that goes on a paragraph: a number other than 1 (pylib/fences.py
  // item()). Bug: "2.     Example" after a line of text started a list, and a fence under it showed as a saved block.
  const late = (m) => Boolean(m) && /\d/.test(m[2]) && parseInt(m[2], 10) !== 1;
  // A `=` underline and a heading (fences.py SETEXT and HEADING).
  const SETEXT = /^ {0,3}=+[ \t]*$/, HEADING = /^ {0,3}#{1,6}(?:[ \t]|$)/;
  // Whether a paragraph goes on after line x (its text in its item), given was, whether one went on before it, as
  // fences.py para() reads it: a blank line, a heading or a rule ends it, and so does a `=` underline under it; a line
  // indented 4 columns where none goes on is indented code and opens none. A late() item goes on it on the next line.
  // Bug: a `=` line was an underline with no paragraph above it, so "2. Example" under "    Intro" and "===" started
  // a list, and a fence under it showed as a saved block, though the engine reads "===" as text.
  const goesOn = (was, x) => Boolean(x.trim()) && !HEADING.test(x) && !RULE.test(x) && !(was && SETEXT.test(x)) && (was || ind(x) < 4);
  // Whether a paragraph goes on after the first line of item m (ITEM's match): its text after its markers, which is
  // indented code when five columns or more follow the marker (colOf()).
  const opensPara = (m) => gapOf(m) <= 4 && (!m[3] || goesOn(false, m[3].replace(/^(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)*/, '')));
  // Whether ITEM's match m, on a line indented under item it (before: the line above), is an item in it, as the engine
  // reads one (fences.py fence() and item()): its marker at most 3 spaces past the item's text, and none of late() on a
  // line that goes on the item's paragraph (it.para, goesOn()). Else the line is text of the item. Bugs: "-     Example"
  // indented six spaces under "- Outer" was an item, and a fence indented eight spaces under it showed as a saved block;
  // "  2. Example" under "- ## Intro" was text, though the heading ends the paragraph, so a fence under it showed as code.
  const nests = (it, m, before) => m[1].length < it.col + 4
    && !(late(m) && before.trim() && typeof it.text[it.text.length - 1] === 'string' && it.para);
  // to (el()'s) for a block that opens on line n of the answer: with no kind (no block saved) from line to.cut on.
  const upTo = (to, n) => (to && Number.isInteger(to.cut) && n >= to.cut ? { ...to, kind: null } : to);
  const writing = (h) => h('p', 'board-from', 'writing a block');
  function itemLine(h, lines, j, it, to, seen) {
    if (ind(lines[j]) < it.col || !FENCE.test(lines[j].slice(it.col))) {
      it.text.push(lines[j].trim());
      it.para = goesOn(it.para, lines[j].slice(Math.min(ind(lines[j]), it.col)));
      return 1;
    }
    it.para = false;
    let k = j;
    while (k < lines.length && (!lines[k].trim() || ind(lines[k]) >= it.col)) k++;
    const [b, n] = blockEl(h, lines.slice(j, k).map((x) => x.slice(it.col)), 0, upTo(to, j), seen);
    for (let x = j; x < j + n; x++) seen.fenced.add(x);
    it.text.push(seen.live && !seen.closed && k === lines.length ? writing(h) : b);
    return n;
  }
  // The item a line indented ind spaces under the last of items goes to: the last item of the list inside it, when that
  // list is the item's last part and ind reaches that item's text (any ind for text, which may run on lazily), else
  // that item.
  const under = (items, ind = Infinity) => {
    const it = items[items.length - 1], last = it.text[it.text.length - 1];
    const sub = last && last.nested === true ? last.items[last.items.length - 1] : null;
    return sub && ind >= sub.col ? sub : it;
  };
  // Item m (ITEM's match) inside item it, which it gives. A switch from bullets to numbers (or back), or a part of the
  // item after the list inside (a rule), starts a list of its own. The list is a part of the item's text, so it is drawn
  // in its place.
  const nestItem = (it, m) => {
    const text = it.text, kind = /\d/.test(m[2]);
    let sub = text[text.length - 1];
    if (!sub || sub.nested !== true || sub.ordered !== kind) text.push(sub = { nested: true, ordered: kind, items: [] });
    const item = { text: [m[3]], n: parseInt(m[2], 10), col: colOf(m), para: opensPara(m) };
    sub.items.push(item);
    return item;
  };
  // The first line lines[j] of item it (m: its ITEM match), when it opens a fence after a bullet marker and 1 to 4
  // spaces: the block, as code, of it and the lines after it that are blank or indented to col (as itemLine() reads
  // one), in place of the item's text. The engine reads such a block but saves none, as its marked opener keeps the
  // marker (fenceblocks, jq/plandecision.jq): it is no block of to and no count of seen.decisions. Gives the count of
  // lines it took: 1 for another line.
  function markFence(h, lines, j, it, m, seen) {
    if (!/^[-*+]$/.test(m[2]) || !/^ {1,4}$/.test(lines[j].slice(m[1].length + 1, m[0].length - m[3].length)) || !FENCE.test(m[3])) return 1;
    let k = j + 1;
    while (k < lines.length && (!lines[k].trim() || ind(lines[k]) >= it.col)) k++;
    const [pre, n, closed] = fence(h, lines.slice(j, k).map((x) => x.slice(it.col)), 0);
    for (let x = j; x < j + n; x++) seen.fenced.add(x);
    it.text = [seen.live && !closed && k === lines.length ? writing(h) : pre];
    it.para = false;
    return n;
  }
  // Read a rule from the item's text column before treating "- - -" as a bullet.
  const listRule = (line, depth, owner) => RULE.test(line)
    || (owner && depth >= owner.col && RULE.test(line.slice(owner.col)));
  // The list at lines[i]: items of its kind (bullet or numbered) at its own indent, each with the items indented 2 or
  // more spaces under it as 1 level inside it (a list a run of one kind), and lines indented under an item as more of
  // its text. A blank line ends it unless an item or an indented rule comes next. A fence on a later line of an item,
  // indented at least as far as the item's text, is a block in the item (blockEl()), up to its closing fence or a line
  // indented less, as the engine's fence reader reads it (pylib/fences.py); a fence on an item's first line is code
  // (markFence()); to and seen are blockEl()'s.
  function list(h, lines, i, to, seen) {
    const top = ITEM.exec(lines[i]), base = top[1].length, ordered = /\d/.test(top[2]), items = [];
    const continuesBullet = (m, adjacent) => !ordered && adjacent && late(m) && under(items).para;
    let j = i;
    for (; j < lines.length; j++) {
      const start = j;
      while (j < lines.length && !lines[j].trim()) j++;
      if (j === lines.length) break;
      const line = lines[j], m = ITEM.exec(line), depth = ind(line);
      const owner = depth >= base + 2 && under(items, depth);
      if (listRule(line, depth, owner)) {
        if (!owner) break;
        owner.text.push(h('hr'));
        continue;
      }
      if (j > start && (!m || depth < base)) break;
      if (m && m[1].length < base + 2) {
        if (continuesBullet(m, j === start)) {
          itemLine(h, lines, j, under(items), to, seen);
          continue;
        }
        if (/\d/.test(m[2]) !== ordered || m[1].length < base) break;
        items.push({ text: [m[3]], n: parseInt(m[2], 10), col: colOf(m), para: opensPara(m) });
        j += markFence(h, lines, j, items[items.length - 1], m, seen) - 1;
      } else if (m && nests(under(items, m[1].length), m, lines[j - 1])) {
        j += markFence(h, lines, j, nestItem(items[items.length - 1], m), m, seen) - 1;
      } else if (/^ {2,}\S/.test(line) && items.length) {
        j += itemLine(h, lines, j, under(items), to, seen) - 1;
      } else break;
    }
    const el = listEl(h, ordered, items[0].n);
    const subEl = (s) => {
      const sub = listEl(h, s.ordered, s.items[0].n);
      s.items.forEach((x) => sub.append(itemEl(h, x.text, s.ordered)));
      return sub;
    };
    items.forEach((it) => el.append(itemEl(h, it.text.map((x) => (x && x.nested === true ? subEl(x) : x)), ordered)));
    return [el, j];
  }
  const json = (s) => { try { return JSON.parse(s); } catch { return undefined; } };
  // A line with a button of label (its code spans as code), which calls go; or the label as plain text, with no go.
  function linkEl(h, label, go) {
    const p = h('p');
    if (!go) return inline(h, p, label);
    const b = inline(h, h('button', 'btn btn-quiet'), label);
    b.type = 'button';
    b.addEventListener('click', go);
    p.append(b);
    return p;
  }
  // The fenced block at lines[i] (fence()): [element, next line]. A closed block of the word the engine reads (jq/
  // plandecision.jq fenceblocks: three backticks and the word) that the engine saved from this answer (to.kind) shows
  // as one line in its place: of a talk turn, a decision block that no note names; of a draft turn, the plan and issues
  // blocks. seen.decisions: the decision blocks of the answer so far, as the engine counts them in its note ("decision
  // block <k> not saved"); seen.fenced gets the lines of the block; seen.closed: whether a fence closes this block.
  function blockEl(h, lines, i, to, seen) {
    const w = BLOCK.exec(lines[i]), got = fence(h, lines, i), j = got[1], kind = to ? to.kind : null;
    seen.closed = got[2];
    if (w && w[1] === 'decision') seen.decisions++;
    if (!w || !kind || !got[2]) return [got[0], j];
    const body = lines.slice(i + 1, j - 1).join('\n');
    if (kind === 'draft' && w[1] === 'plan') {
      const box = h('div');
      box.append(h('p', 'board-from', 'Plan draft'), el(h, body));
      return [box, j];
    }
    const v = json(body);
    if (kind === 'draft' && w[1] === 'issues' && Array.isArray(v)) {
      return [linkEl(h, `Issues draft: ${v.length} issue${v.length === 1 ? '' : 's'}`, to.issues ? () => to.issues() : null), j];
    }
    const d = kind === 'talk' && w[1] === 'decision' && !to.notSaved.has(seen.decisions) ? decisionEl(h, v, to) : null;
    return [d || got[0], j];
  }
  // The line of decision v (a block's JSON) that the engine saved: a button to it, or plain text when the plan no
  // longer has it; null when v has no id.
  function decisionEl(h, v, to) {
    if (!v || typeof v !== 'object' || typeof v.id !== 'string' || !v.id) return null;
    const title = to.decisions.get(v.id);
    if (title === undefined) return linkEl(h, `Decision ${v.id}: ${typeof v.title === 'string' ? v.title : ''}`);
    return linkEl(h, `Decision ${v.id}: ${title}`, to.decision ? () => to.decision(v.id) : null);
  }
  // The paragraph of text p; the engine's line of a mockup saved, with to given, is a button to that version, or plain
  // text when the plan no longer has it.
  function paraEl(h, p, to) {
    const v = to ? MOCKUP.exec(p) : null;
    if (!v) return inline(h, h('p'), p);
    return linkEl(h, `Mockup ${v[1]}`, to.mockups instanceof Set && to.mockups.has(v[1]) && to.mockup ? () => to.mockup(v[1]) : null);
  }
  // h: the Board's element maker (app.js h(tag, cls, text)); text: the answer; to: what the page knows of the plan and
  // its moves, for the blocks the engine saves in an answer, or none to draw them as code: {kind: what the engine saved
  // from the answer, 'talk' (its decision blocks), 'draft' (its plan and issues blocks) or null (none); notSaved: with
  // talk, a Set of the numbers of the decision blocks the engine's notes name; decisions: a Map of the plan's decisions,
  // id to title; decision(id), issues() and mockup(name): links to saved work; mockups: a Set of mockup versions}.
  // A missing action leaves its line as plain text.
  // From the first line outside a block that the engine's fence reader may read in another way than this part does
  // (odd()), no block shows as saved: from there the engine's blocks, and its count of them, which its notes name, may
  // differ from this part's. The blocks before that line are read alike, so they keep their lines. Bug: one such line
  // after the last block (a closing "<!-- end -->", a fence after "1. ") made every block of the answer code.
  // live: the answer is still being written: a fenced block that no fence closes and that
  // runs to the end of the text, as this part reads its fences, shows as the line "writing a block" in its place.
  // whole: draw text over MAX as Markdown too, for a text whose own reader limits its size (a plan's spec).
  // heads: a list that gets the text of each "# " heading drawn, outside quotes, so that no caller reads headings in a
  // way of its own. Bug: such a reading took a "# " line in the code of a list item as a heading.
  function el(h, text, to, live, whole, heads) {
    const s = String(text ?? '');
    if (s.length > MAX && !whole)return h('div', 'plan-md', s);
    const lines = s.replace(/\r\n?/g, '\n').split('\n');
    let seen = { decisions: 0, fenced: new Set(), live: Boolean(live), heads }, box = draw(h, lines, to, seen);
    const cut = to && to.kind ? lines.findIndex((x, n) => !seen.fenced.has(n) && odd(lines, n)) : -1;
    if (cut >= 0) {
      to = { ...to, cut };
      seen = { decisions: 0, fenced: new Set(), live: Boolean(live) };
      box = draw(h, lines, to, seen);
    }
    return box;
  }
  // A paragraph at lines[i]: runs to a blank line or a line that starts a block; a late() item goes on it while the
  // engine's paragraph goes on (goesOn(), from none before line i). Bug: "2. Example" after "Intro" and "===" was text,
  // so a fence under it showed as code.
  function paragraph(h, lines, i, to) {
    let j = i + 1, open = goesOn(false, lines[i]);
    while (j < lines.length && lines[j].trim() && ((open && late(ITEM.exec(lines[j]))) || !starts(lines, j))) open = goesOn(open, lines[j++]);
    return [paraEl(h, lines.slice(i, j).map((x) => x.trim()).join('\n'), to), j];
  }
  // Consecutive ">" lines drawn recursively into a blockquote. Engine fence readers ignore fences in quotes
  // (pylib/fences.py), so pass no saved-block target and isolated seen state so outer odd() still sees raw quote lines.
  function blockquote(h, lines, i, seen) {
    const inner = [];
    let j = i;
    while (j < lines.length && QUOTE.test(lines[j])) inner.push(QUOTE.exec(lines[j++])[1]);
    return [draw(h, inner, null, { decisions: 0, fenced: new Set(), live: seen.live && j === lines.length }, h('blockquote')), j];
  }
  // The lines of an answer drawn into one element (el()'s; seen: blockEl()'s, and live: replace an unclosed fence at
  // the end of lines in place with "writing a block"; heads: a list that gets the text of each "# " heading drawn, if
  // given; box: optional target element, defaulting to div.plan-md).
  function draw(h, lines, to, seen, box = h('div', 'plan-md')) {
    let i = 0;
    while (i < lines.length) {
      const line = lines[i];
      let got;
      if (!line.trim()) { i++; continue; }
      if (FENCE.test(line)) {
        got = blockEl(h, lines, i, upTo(to, i), seen);
        for (let x = i; x < got[1]; x++) seen.fenced.add(x);
        if (seen.live && !seen.closed) got[0] = writing(h);
      }
      else if (HEAD.test(line)) {
        const m = HEAD.exec(line);
        if (m[1] === '#') seen.heads?.push(m[2]);
        // The page title owns h1. Embedded headings stop at HTML's h6.
        got = [inline(h, h(`h${Math.min(6, m[1].length + 1)}`, 'plan-md-h'), m[2]), i + 1];
      }
      else if (RULE.test(line)) got = [h('hr'), i + 1];
      else if (QUOTE.test(line)) got = blockquote(h, lines, i, seen);
      else if (HTML.test(line)) {
        let j = i + 1;
        if (/^ {0,3}<![A-Za-z]/.test(line)) {
          while (j < lines.length && !lines[j - 1].includes('>')) j++;
        }
        got = [h('p', null, lines.slice(i, j).join('\n').trim()), j];
      }
      else if (isTable(lines, i)) got = table(h, lines, i);
      else if (ITEM.exec(line) && ITEM.exec(line)[1].length < 4) got = list(h, lines, i, to, seen);
      else got = paragraph(h, lines, i, to);
      box.append(got[0]);
      i = got[1];
    }
    return box;
  }
  // The version (a number) that answer s names on its last line, as the engine saved a mockup turn's answer before its
  // lines named the version (planline(), lib/planrun.sh): its line of the mockup saved; 0 when that line is none.
  const mockupTurn = (s) => {
    const v = MOCKUP.exec(String(s ?? '').split('\n').pop());
    return v ? Number(v[1].slice(1)) : 0;
  };
  // The non-blank lines of Markdown text outside top-level fenced code blocks, trimmed, using FENCE and fenceEnd().
  function unfencedLines(text) {
    const lines = String(text ?? '').replace(/\r\n?/g, '\n').split('\n'), out = [];
    for (let i = 0; i < lines.length; i++) {
      if (FENCE.test(lines[i])) i = fenceEnd(lines, i)[0];
      else if (lines[i].trim()) out.push(lines[i].trim());
    }
    return out;
  }
  function planPayload(value) {
    if (Array.isArray(value)) return value.some((issue) => typeof issue?.title === 'string');
    return value && typeof value === 'object' && ('issues' in value || 'plan' in value ||
      'decisions' in value || ('id' in value && 'options' in value) || ('title' in value && 'body' in value));
  }
  // A raw draft or decision can span lines. Ignore brackets inside JSON strings.
  function payloadEnd(lines, start) {
    let depth = 0;
    for (let i = start; i < lines.length; i++) {
      for (const c of lines[i].replace(/"(?:\\.|[^"\\])*"/g, '')) {
        if (c === '{' || c === '[') depth++;
        if (c === '}' || c === ']') depth--;
      }
      if (depth <= 0) return planPayload(json(lines.slice(start, i + 1).join('\n'))) ? i : -1;
    }
    return -1;
  }
  const MOCKUP_PAGE = /^\s*(?:<!doctype html\b|<html\b|<!-- From:)/i;
  function engineFence(lang, body) {
    return /^(decision|plan|issues|draft|mockup|html)$/i.test(lang) || MOCKUP_PAGE.test(body) || planPayload(json(body));
  }
  // planrun.sh wraps an optional revision before PLANDRAFT, even in saved turns without a mode.
  function ownerLines(source) {
    const form = source.indexOf('# The form of a plan and its issues');
    if (form < 2 || !source[form - 2].startsWith('Write the plan and its issues from the decisions as chosen')) return source;
    const end = source.findIndex((line) => line.endsWith('. Write the plan and its issues again so that this check passes.'));
    const start = source[0].startsWith('Your last draft failed this check: ') && end >= 0 && source[end + 1] === '' ? end + 2 : 0;
    const revision = source[start] === 'Revise the drafted plan and its issues with these changes from the owner:';
    return source.slice(revision ? start + 1 : start, form - 2);
  }
  function proseTurns(messages) {
    const turns = [];
    for (const m of messages || []) {
      if (!['assistant', 'user'].includes(m?.role) || typeof m.text !== 'string') continue;
      const raw = m.text.replace(/\r\n?/g, '\n').split('\n'), lines = [];
      const source = m.role === 'user' ? ownerLines(raw) : raw;
      for (let i = 0; i < source.length; i++) {
        const line = source[i], s = line.trim(), fence = FENCE.exec(line);
        if (s === '# The form of a plan and its issues') break;
        if (fence) {
          const [end] = fenceEnd(source, i), lang = line.slice(fence[0].length).trim();
          const body = source.slice(i + 1, end).join('\n');
          if (!engineFence(lang, body)) lines.push(source.slice(i, end + 1).join('\n'));
          i = end;
          continue;
        }
        if (MOCKUP_PAGE.test(s)) {
          while (i < source.length && !/<\/html>/i.test(source[i])) i++;
          continue;
        }
        if (/^(?:\{\s*(?:"|$)|\[\s*(?:\{|$))/.test(s)) {
          const end = payloadEnd(source, i);
          if (end >= i) { i = end; continue; }
        }
        if (!mockupTurn(s)) lines.push(line);
      }
      const text = lines.join('\n').trim();
      if (text) turns.push({ role: m.role, text });
    }
    return turns;
  }
  window.PLAN_MD = { el, inline, mockupTurn, unfencedLines, proseTurns };
})();
