// SPDX-License-Identifier: Apache-2.0
// The planner's answer in Plan's chat (parts/plan-chat.js msgEl) as Markdown: headings of level 1 to 4, paragraphs,
// bold, italic, code spans, fenced code blocks, bullet and numbered lists with 1 level inside them, tables with a
// header row, and rules. A link shows as its text and its address in brackets, and is not a link. Every node is made
// by h() (createElement and textContent) or is a text node: no text of the answer is set as HTML, so a line of HTML
// shows as text. It loads before plan-chat.js (panels/index.js DASH_PARTS), which reads window.PLAN_MD at each draw.
(() => {
  'use strict';
  const MAX = 200000;  // a longer answer is drawn as plain text, with its line breaks
  const FENCE = /^ {0,3}(`{3,}|~{3,})/;
  const HEAD = /^ {0,3}(#{1,4})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$/;
  const RULE = /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/;
  const ITEM = /^( *)([-*+]|\d{1,9}[.)])[ \t]+(.*)$/;
  const SEP = /^ *\|? *:?-+:? *(?:\| *:?-+:? *)*\|? *$/;
  // A line that opens or closes an HTML tag, or a comment: a block of its own, drawn as written.
  const HTML = /^ {0,3}(?:<\/?[A-Za-z][A-Za-z0-9-]*(?:[\s/>]|$)|<!--)/;
  // Code span (the shared text parts' CODE, DASH_APP.text in parts/app-text.js, as its groups 1 and 2); bold (** or
  // __); italic (* or _, an _ not inside a word); link [text](address). Made at the first draw, when app-text.js is in.
  let INLINE = null;
  const inlineRe = () => INLINE || (INLINE = new RegExp(`${window.DASH_APP.text.CODE.source}|\\*\\*(\\S(?:[\\s\\S]*?\\S)?)\\*\\*|__(\\S(?:[\\s\\S]*?\\S)?)__|\\*(\\S(?:[^*]*?\\S)?)\\*|(?<!\\w)_(\\S(?:[^_]*?\\S)?)_(?!\\w)|\\[([^\\]\\n]+)\\]\\(([^)\\s]+)\\)`, 'g'));

  // Text s into node: its code spans, bold, italic and links as elements, the rest as text nodes.
  function inline(h, node, s) {
    let at = 0;
    for (const m of s.matchAll(inlineRe())) {
      if (m.index > at) node.append(s.slice(at, m.index));
      if (m[2] !== undefined) node.append(h('code', 'why-code', window.DASH_APP.text.unpad(m[2])));
      else if (m[3] !== undefined || m[4] !== undefined) node.append(inline(h, h('strong'), m[3] ?? m[4]));
      else if (m[5] !== undefined || m[6] !== undefined) node.append(inline(h, h('em'), m[5] ?? m[6]));
      else { inline(h, node, m[7]); node.append(` (${m[8]})`); }
      at = m.index + m[0].length;
    }
    if (at < s.length) node.append(s.slice(at));
    return node;
  }
  // The cells of a table row: the text between its bars (\| is a bar in a cell), with no outer bar.
  const cells = (line) => line.trim().replace(/^\|/, '').replace(/(?<!\\)\|$/, '').split(/(?<!\\)\|/).map((c) => c.trim().replace(/\\\|/g, '|'));
  const isTable = (lines, i) => lines[i].includes('|') && i + 1 < lines.length && SEP.test(lines[i + 1])
    && lines[i + 1].includes('|') && cells(lines[i + 1]).length === cells(lines[i]).length;
  const starts = (lines, i) => FENCE.test(lines[i]) || HEAD.test(lines[i]) || RULE.test(lines[i]) || ITEM.test(lines[i]) || HTML.test(lines[i]) || isTable(lines, i);

  // The fenced block at lines[i]: [pre, the line after its closing fence (or the end, when none closes it)].
  function fence(h, lines, i) {
    const mark = FENCE.exec(lines[i])[1], close = new RegExp(`^ {0,3}${mark[0] === '`' ? '`' : '~'}{${mark.length},}[ \\t]*$`);
    let j = i + 1;
    while (j < lines.length && !close.test(lines[j])) j++;
    const pre = h('pre', 'plan-md-pre');
    pre.append(h('code', null, lines.slice(i + 1, j).join('\n')));
    return [pre, Math.min(j + 1, lines.length)];
  }
  function table(h, lines, i) {
    const head = cells(lines[i]), t = h('table', 'cmp-table'), thead = h('thead'), tbody = h('tbody'), hr = h('tr');
    head.forEach((c) => hr.append(inline(h, h('th'), c)));
    thead.append(hr);
    let j = i + 2;
    // A row holds a bar; a line that starts another block (a heading "## A | B") ends the table.
    for (; j < lines.length && lines[j].trim() && lines[j].includes('|') && !starts(lines, j); j++) {
      const row = cells(lines[j]), tr = h('tr');
      head.forEach((_, k) => tr.append(inline(h, h('td'), row[k] ?? '')));
      tbody.append(tr);
    }
    t.append(thead, tbody);
    return [t, j];
  }
  const listEl = (h, ordered, first) => {
    const l = h(ordered ? 'ol' : 'ul');
    if (ordered && first !== 1) l.start = first;
    return l;
  };
  // The list at lines[i]: items of its kind (bullet or numbered) at its own indent, each with the items indented 2 or
  // more spaces under it as 1 level inside it (a list a run of one kind), and lines indented under an item as more of
  // its text. A blank line ends it unless an item comes next; a rule ends it.
  function list(h, lines, i) {
    const top = ITEM.exec(lines[i]), base = top[1].length, ordered = /\d/.test(top[2]), items = [];
    let j = i;
    for (; j < lines.length; j++) {
      const line = lines[j], m = ITEM.exec(line);
      if (!line.trim()) {
        let k = j + 1;
        while (k < lines.length && !lines[k].trim()) k++;
        if (k < lines.length && ITEM.test(lines[k]) && ITEM.exec(lines[k])[1].length >= base) continue;
        break;
      }
      if (RULE.test(line)) break;  // "- - -" is a rule, not an item
      if (m && m[1].length < base + 2) {
        if (/\d/.test(m[2]) !== ordered || m[1].length < base) break;
        items.push({ text: [m[3]], n: parseInt(m[2], 10), subs: [] });
      } else if (m && items.length) {
        // An item inside: a switch from bullets to numbers (or back) starts a list of its own kind.
        const subs = items[items.length - 1].subs, kind = /\d/.test(m[2]);
        if (!subs.length || subs[subs.length - 1].ordered !== kind) subs.push({ ordered: kind, items: [] });
        subs[subs.length - 1].items.push({ text: [m[3]], n: parseInt(m[2], 10) });
      } else if (/^ {2,}\S/.test(line) && items.length) {
        const subs = items[items.length - 1].subs, last = subs[subs.length - 1];
        (last ? last.items[last.items.length - 1] : items[items.length - 1]).text.push(line.trim());
      } else break;
    }
    const el = listEl(h, ordered, items[0].n);
    items.forEach((it) => {
      const li = inline(h, h('li'), it.text.join('\n'));
      it.subs.forEach((s) => {
        const sub = listEl(h, s.ordered, s.items[0].n);
        s.items.forEach((x) => sub.append(inline(h, h('li'), x.text.join('\n'))));
        li.append(sub);
      });
      el.append(li);
    });
    return [el, j];
  }
  // h: the Board's element maker (app.js h(tag, cls, text)); text: the answer; to: the page's moves, for the blocks
  // the engine saves in an answer (none of which this part draws yet).
  function el(h, text, to) {  // eslint-disable-line no-unused-vars
    const s = String(text ?? '');
    if (s.length > MAX) return h('div', 'plan-md', s);
    const box = h('div', 'plan-md'), lines = s.replace(/\r\n?/g, '\n').split('\n');
    let i = 0;
    while (i < lines.length) {
      const line = lines[i];
      let got;
      if (!line.trim()) { i++; continue; }
      if (FENCE.test(line)) got = fence(h, lines, i);
      else if (HEAD.test(line)) { const m = HEAD.exec(line); got = [inline(h, h(`h${m[1].length}`, 'plan-md-h'), m[2]), i + 1]; }
      else if (RULE.test(line)) got = [h('hr'), i + 1];
      else if (HTML.test(line)) got = [h('p', null, line.trim()), i + 1];
      else if (isTable(lines, i)) got = table(h, lines, i);
      else if (ITEM.exec(line) && ITEM.exec(line)[1].length < 4) got = list(h, lines, i);
      else {
        let j = i + 1;
        while (j < lines.length && lines[j].trim() && !starts(lines, j)) j++;
        got = [inline(h, h('p'), lines.slice(i, j).map((x) => x.trim()).join('\n')), j];
      }
      box.append(got[0]);
      i = got[1];
    }
    return box;
  }
  window.PLAN_MD = { el };
})();
