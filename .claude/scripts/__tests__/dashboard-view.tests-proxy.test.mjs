// SPDX-License-Identifier: Apache-2.0
// The Tests page's proxy checks (#780): the Proxy checks chip on a file's row with its lines and the comment that says
// why beside it, and the Proxy checks filter. Shared setup: dashboard-view.helpers.mjs (TA.snap(): the three files of
// TESTS, with the Tests model and the actions).
import assert from 'node:assert/strict';
import { boot, cssAt, deliver, cases, TA, panel, setSize } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, X, snap, tp, rowOf } = TA;
const E2E = 'conveyor/tests/e2e.test.sh';

// Bug it catches: a test file that runs other test files or polls a real process looked like any other on the Tests
// page, so a check through a proxy, and whether a comment says why, could not be found; or the chip or the filter
// showed a file with no proxy line ([] from the engine) too.
test('Tests proxy: the Proxy checks chip names the lines and their why, and the filter shows the marked files only', () => {
  const d = snap();
  const files = d.panels.tests.data.tests.files, of = (f) => files.find((x) => x.file === f);
  of(E2E).proxy = [{ line: 12, kind: 'runs', text: 'bash conveyor/tests/a.test.sh', why: 'only a whole run shows its exit status' },
    { line: 40, kind: 'polls', text: "wait_until '[ -s out ]'", why: null }];
  of(X).proxy = [{ line: 7, kind: 'polls', text: 'wait_until ready', why: null }];
  of(MERGE).proxy = [];
  const w = boot({ tab: 'tests' });
  deliver(w, d);
  const chip = Array.from(tp(w).querySelectorAll('[data-act="filter"]')).find((b) => b.dataset.filter === 'proxy');
  assert.equal(chip.textContent, 'Proxy checks 2');
  assert.equal(rowOf(w, MERGE).querySelector('.tests-proxy'), null, 'a file with no proxy line has no chip');
  assert.equal(rowOf(w, E2E).querySelector('.tests-proxy').textContent, 'Proxy checks: lines 12, 40');
  assert.equal(rowOf(w, X).querySelector('.tests-proxy').textContent, 'Proxy checks: line 7');
  assert.deepEqual(Array.from(rowOf(w, E2E).querySelectorAll('.tests-proxy-why'), (s) => s.textContent),
    ['Line 12 runs another test file or the suite runner: why: only a whole run shows its exit status', 'Line 40 polls a real process: no comment says why']);
  chip.click();
  assert.deepEqual(Array.from(tp(w).querySelectorAll('.tests-row'), (r) => r.dataset.file).sort(), [E2E, X].sort(), 'the Proxy checks filter shows the marked files alone');
});

// Bug it catches (#2637): each proxy line's why was a nowrap span in a flex row that did not wrap, so a row with
// proxy lines made the Status cell one line as long as all its whys together, and the Tests table ran 3,400 to 12,000+
// px wide at 1440px with its Status text cut at the panel's edge; the Proxy checks chip, nowrap too, listed all 37 line
// numbers of a real file as one line of about 940px. jsdom lays nothing out, so the case reads what sets the cell's
// least width: the chips of a row wrap, and no text in the cell is a run that cannot break longer than 40 characters
// (about 270px at 12px), neither a nowrap text nor a word with no overflow-wrap.
test('Tests proxy: at 1440px no text in the Status cell of a 37-line proxy row is too long to wrap', () => {
  const d = snap();
  const files = d.panels.tests.data.tests.files, of = (f) => files.find((x) => x.file === f);
  const long = 'conveyor/tests/a-very-long-test-file-name-with-no-space-in-it.test.sh';
  of(E2E).proxy = Array.from({ length: 37 }, (_, i) => ({ line: 100 + i * 7, kind: i % 2 ? 'polls' : 'runs', text: `bash ${long}`, why: `only a whole run of ${long} shows its exit status` }));
  const w = boot({ tab: 'tests', width: 1440 });
  deliver(w, d);
  const st = w.document.createElement('style'); st.textContent = cssAt(1440); w.document.head.append(st);
  const css = (el) => w.getComputedStyle(el);
  const chip = rowOf(w, E2E).querySelector('.tests-proxy'), cell = chip.closest('td');
  assert.equal(css(chip.parentElement).flexWrap, 'wrap', 'the Status chips of a row wrap to the next line, not past the panel');
  assert.equal(rowOf(w, E2E).querySelectorAll('.tests-proxy-why').length, 37, 'each proxy line has its why');
  assert.equal(stuck(w, cell, 40), undefined);
});

// The first element in cell (or the cell itself) whose width or min-width app.css sets wider than max ch, said as the
// element and the value, or undefined. jsdom gives a ch value in px by the element's font size, so max ch is read the
// same way, from a probe span in the element. A value in a unit other than px or ch is said too: it cannot be held to max.
// An element that takes no room in the column (not shown, or placed absolute or fixed, as a head's hint), and all in
// it, is passed over: its width does not widen the column.
// The sides of each element (its left and right padding, border and margin; a cell has no margin) add to the column's
// least width too, and nest: a chip's sides add to its cell's. So the sides of each element and all its parents up to
// the cell, summed, are held to side ch; a value that is not 0, auto or in px is said too.
function wider(w, cell, max, side) {
  const out = [], sides = new Map([[cell.parentNode, 0]]);
  const tag = (el) => `<${el.tagName.toLowerCase()} class="${el.className}">`;
  for (const el of [cell, ...cell.querySelectorAll('*')]) {
    if (out.some((o) => o.contains(el))) continue;
    const s = w.getComputedStyle(el), probe = w.document.createElement('span');
    if (s.display === 'none' || /^(absolute|fixed)$/.test(s.position)) { out.push(el); continue; }
    probe.style.minWidth = `${max}ch`;
    probe.style.maxWidth = `${side}ch`;
    el.append(probe);
    const ps = w.getComputedStyle(probe), limit = ps.minWidth, room = ps.maxWidth;
    probe.remove();
    const cap = /^(\d+(?:\.\d+)?)px$/.exec(limit), sideCap = /^(\d+(?:\.\d+)?)px$/.exec(room);
    assert.ok(cap && sideCap, `${max}ch and ${side}ch read as px in ${tag(el)}: ${limit}, ${room}`);
    for (const [prop, v] of [['width', s.width], ['min-width', s.minWidth]]) {
      if (/^(|auto|0)$/.test(v)) continue;
      const px = /^(\d+(?:\.\d+)?)px$/.exec(v);
      if (!px || Number(px[1]) > Number(cap[1])) return `${tag(el)} has ${prop}: ${v}, over ${max}ch (${limit}) or not in px`;
    }
    let sum = sides.get(el.parentNode) ?? 0;
    for (const end of ['left', 'right']) {
      const border = /^(|none|hidden)$/.test(s.getPropertyValue(`border-${end}-style`)) ? '0' : s.getPropertyValue(`border-${end}-width`);
      const parts = [['padding', s.getPropertyValue(`padding-${end}`)], ['border', border]];
      if (el !== cell) parts.push(['margin', s.getPropertyValue(`margin-${end}`)]);
      for (const [prop, v] of parts) {
        if (/^(|auto|0)$/.test(v)) continue;
        const px = /^(-?\d+(?:\.\d+)?)px$/.exec(v);
        if (!px) return `${tag(el)} has ${prop}-${end}: ${v}, not in px`;
        sum += Number(px[1]);
      }
    }
    if (sum > Number(sideCap[1])) return `${tag(el)} and its parents in the cell have sides of ${sum}px, over ${side}ch (${room})`;
    sides.set(el, sum);
  }
  return undefined;
}

// The first text in cell (or the cell itself) with a run that cannot break longer than max characters, said as the
// element and the run, or undefined: a nowrap or pre text is one run, else each word with no overflow-wrap is one.
function stuck(w, cell, max) {
  for (const el of [cell, ...cell.querySelectorAll('*')]) {
    const own = Array.from(el.childNodes).filter((n) => n.nodeType === 3).map((n) => n.textContent).join('').trim();
    if (!own) continue;
    const s = w.getComputedStyle(el), runs = /^(nowrap|pre)$/.test(s.whiteSpace) ? [own]
      : (/^(anywhere|break-word)$/.test(s.overflowWrap) ? [] : own.split(/\s+/));
    const over = runs.find((r) => r.length > max);
    if (over !== undefined) return `<${el.tagName.toLowerCase()} class="${el.className}"> has a run of ${over.length} characters that cannot wrap: "${over}"`;
  }
  return undefined;
}

// Bug it catches: at 1440px with the Tests panel set to Small (about 420px), the table's columns need about 750px even
// when each head wraps, so Status, the last column, was out of view until the user scrolled sideways. jsdom lays
// nothing out (and the owner allows no browser test), so this reads the computed style app.css gives at 1440px: the
// heading and every row's Status cell, proxy row too, stay at the scroller's right edge over the panel's fill. Bug
// caught too: a wholeOnly file's cost sentence and the chips were nowrap, so the pinned cell was wider than the panel,
// cut its sentence and covered File; no text in a Status cell may have a run that cannot break longer than 16
// characters, the column's least width (16ch), so File's 24ch and Status fit side by side in the Small panel.
test('Tests proxy: a Small Tests panel at 1440px keeps every Status cell at the right edge with no sideways scroll', () => {
  const d = snap(), files = d.panels.tests.data.tests.files;
  files.find((f) => f.file === E2E).proxy = [{ line: 12, kind: 'runs', text: 'bash conveyor/tests/a.test.sh', why: null }];
  files.find((f) => f.file === X).wholeOnly = true;
  const w = boot({ tab: 'tests', width: 1440 });
  deliver(w, d);
  const st = w.document.createElement('style'); st.textContent = cssAt(1440); w.document.head.append(st);
  setSize(w, 'tests', 'small');
  assert.equal(panel(w, 'tests').dataset.size, 'small', 'the width menu set the Tests panel to Small');
  const table = panel(w, 'tests').querySelector('.tests-scroll > .tests-table');
  const rows = Array.from(table.querySelectorAll('thead tr, tbody tr.tests-row'));
  assert.ok(rows.length >= 3, `the head and two or more file rows are drawn: ${rows.length}`);
  const fill = w.getComputedStyle(panel(w, 'tests')).backgroundColor;
  assert.notEqual(fill, 'rgba(0, 0, 0, 0)', 'the panel has a fill of its own');
  for (const tr of rows) {
    const last = tr.lastElementChild, s = w.getComputedStyle(last), what = `${tr.dataset.file || 'the head row'}: its last cell`;
    assert.equal(last.classList.contains('tests-status'), true, `${what} is the Status cell`);
    assert.equal(s.position, 'sticky', `${what} stays in view while the figures scroll`);
    assert.equal(s.right, '0px', `${what} sits at the scroller's right edge`);
    assert.equal(s.backgroundColor, fill, `${what} has the panel's fill, so the figures under it do not show through`);
    if (tr.dataset.file) assert.equal(stuck(w, last, 16), undefined, `${what} has no run that cannot wrap past its 16ch`);
    // Bug it catches (self-heals list h76f932a21198): the run check alone passed a Status cell, or a chip in it, given
    // a width or a min-width wider than the panel. The head's Status cell is checked too: it shares the column, so a
    // min-width on it alone widens every row's Status. The column's least width is the widest of its min-widths and
    // its runs that cannot wrap, plus padding, so with both held to 16ch it fits beside File's 24ch.
    // Bug it catches too: a padding, border or margin was not read, so `th.tests-status { padding-left: 500px }`, or a
    // large padding on a chip, pushed Status past the panel and the case still passed. The sides, nested, are held to
    // 8ch: 16ch and 8ch with File's 24ch and its padding stay inside the Small panel.
    assert.equal(wider(w, last, 16, 8), undefined, `${what} sets no width over 16ch and no sides over 8ch`);
  }
  assert.ok(rowOf(w, X).querySelector('.tests-status .tests-whole-cost'), 'the wholeOnly row shows its cost sentence');
  assert.ok(rowOf(w, E2E).querySelector('.tests-status .tests-proxy-why'), 'the proxy row shows its why');
});

// Bug it catches: the width check read only width and min-width, so a large padding on the Status heading or on a chip
// in a Status cell widened Status past the Small panel and the case above still passed. This adds the review's proof
// rule (and the same padding on a chip) to app.css's rules, and the check must name each one.
test('Tests proxy: a large padding on the Status heading or on a Status chip fails the Small panel width check', () => {
  const w = boot({ tab: 'tests', width: 1440 });
  deliver(w, snap());
  const st = w.document.createElement('style');
  st.textContent = `${cssAt(1440)}\n.tests-table th.tests-status { padding-left: 500px; }\n.tests-table .tests-status .chip-ok { padding-right: 500px; }`;
  w.document.head.append(st);
  setSize(w, 'tests', 'small');
  const table = panel(w, 'tests').querySelector('.tests-scroll > .tests-table');
  const head = table.querySelector('thead th.tests-status'), chip = table.querySelector('tbody td.tests-status .chip-ok');
  assert.ok(head && chip, 'the Status heading and a Status cell with an ok chip are drawn');
  const proof = 'th.tests-status { padding-left: 500px }';
  assert.match(wider(w, head, 16, 8) || '', /^<th class="[^"]*tests-status[^"]*"> and its parents in the cell have sides of 508px/, `with ${proof}, the heading is named`);
  const msg = wider(w, chip.closest('td'), 16, 8) || '';
  assert.match(msg, /^<span class="chip chip-ok[^"]*"> and its parents in the cell have sides of 524px/, `with .chip-ok { padding-right: 500px }, the chip is named: ${msg}`);
});

// Bug it catches: the sticky Status heading is a stacking context of its own, so its hint (below it, z-index 5) is held
// at the heading's level, and the sticky Status cells of the rows after it (the same level, later in the page) painted
// over the hint. The heading must stack above those cells. jsdom lays nothing out: the case reads the computed z-index.
// Bug it catches too: the hint (up to 32ch) opened to the right from the left of the narrow Status column, which is
// pinned to the right edge of .tests-scroll, so the box cut off its right part. It must open to the left.
test('Tests proxy: the Status heading stacks above the sticky Status cells, so its hint shows over the rows', () => {
  const w = boot({ tab: 'tests', width: 1440 });
  deliver(w, snap());
  const st = w.document.createElement('style'); st.textContent = cssAt(1440); w.document.head.append(st);
  setSize(w, 'tests', 'small');
  const table = panel(w, 'tests').querySelector('.tests-scroll > .tests-table');
  const head = table.querySelector('thead th.tests-status'), cells = Array.from(table.querySelectorAll('tbody tr.tests-row > td.tests-status'));
  assert.ok(head && head.querySelector('.tests-hint'), 'the Status heading has its hint');
  assert.ok(cells.length >= 2, `two or more file rows have a Status cell: ${cells.length}`);
  const z = (el) => { const v = w.getComputedStyle(el).zIndex; return v === 'auto' || v === '' ? 0 : Number(v); };
  assert.equal(w.getComputedStyle(head).position, 'sticky', 'the heading stays sticky');
  cells.forEach((c) => assert.ok(z(head) > z(c), `the heading (z-index ${z(head)}) stacks above ${c.parentNode.dataset.file}'s Status cell (z-index ${z(c)})`));
  const hint = w.getComputedStyle(head.querySelector('.tests-hint'));
  assert.equal(w.getComputedStyle(head).right, '0px', 'the Status column is pinned to the right edge');
  assert.deepEqual([hint.right, hint.left], ['0px', 'auto'], 'the Status hint is held at the right of its heading and opens to the left, inside the scroll box');
  const other = w.getComputedStyle(table.querySelector('thead th:not(.tests-status) .tests-hint'));
  assert.equal(other.left, '0px', 'a heading not pinned to the right keeps its hint at its left');
});
