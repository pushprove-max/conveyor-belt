// SPDX-License-Identifier: Apache-2.0
// Redesign B at desktop, tablet and phone widths: at 1024px and 768px the head line puts its status and times on a
// second line and its buttons on a third, so it is never wider than the window; at 390px each control of Overview and
// Rules is 44px high or more. jsdom lays nothing out and applies no @media rule, so cssAt() keeps the @media blocks of
// app.css that match a window of the given width, unwrapped, and drops the others; each case then reads the computed
// styles of the drawn page. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, css, deliver, full, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// One media condition: a comma list of `(min-width: Npx)` and `(max-width: Npx)` joined by `and`. Any other feature
// (prefers-color-scheme, prefers-reduced-motion) is false: the page is checked with the defaults.
const matches = (cond, width) => cond.split(',').some((one) => one.trim().split(/\s+and\s+/).every((f) => {
  const m = /^\((min|max)-width:\s*(\d+)px\)$/.exec(f.trim());
  if (!m) return false;
  return m[1] === 'min' ? width >= Number(m[2]) : width <= Number(m[2]);
}));
// app.css as a window `width` px wide reads it: each matching @media block unwrapped, each other one left out.
function cssAt(width) {
  const src = css.replace(/\/\*[\s\S]*?\*\//g, '');
  let out = '', i = 0;
  for (let at = src.indexOf('@media', i); at >= 0; at = src.indexOf('@media', i)) {
    out += src.slice(i, at);
    const open = src.indexOf('{', at);
    let depth = 1, j = open + 1;
    for (; depth > 0; j++) { if (src[j] === '{') depth++; else if (src[j] === '}') depth--; }
    if (matches(src.slice(at + 6, open), width)) out += src.slice(open + 1, j - 1);
    i = j;
  }
  return out + src.slice(i);
}
function page(width, tab) {
  const w = boot({ width, tab });
  deliver(w, full());
  const st = w.document.createElement('style'); st.textContent = cssAt(width); w.document.head.append(st);
  return w;
}
const style = (w, sel) => w.getComputedStyle(w.document.querySelector(sel));

// The controls the owner listed for a phone, and each summary in a panel; the mockup adds the machine head's fold,
// a Rules group's toggle, the head tiles and each button in a panel.
const CONTROLS = ['.btn', '.tab', '.tool', '.field', '.rules-tog', '.metrics-tab', '.board-fold', '.rules-index-item', '.machine-fold',
  '.rules-group-toggle', '.stat', '.panel summary', '.panel button'];
const tall = (w, el) => { const s = w.getComputedStyle(el); return Math.max(parseFloat(s.minHeight) || 0, parseFloat(s.height) || 0); };
function shortOnes(w) {
  const short = [], seen = new Set();
  for (const sel of CONTROLS) for (const el of w.document.querySelectorAll(sel)) {
    seen.add(sel);
    if (tall(w, el) < 44) short.push(`${sel} "${el.textContent.trim().slice(0, 30)}" ${tall(w, el)}px`);
  }
  return { short, seen };
}

// Bug it catches: at 390px a control under 44px, too small for a finger: a .btn at 36px, a .tool at 40px, or a part's
// own smaller height (.machine .btn at 32px) over the phone's rule.
// Each tab's list: the controls the snapshot draws there, so the check is never of an empty page.
const DRAWN = { overview: ['.btn', '.tab', '.tool', '.stat', '.panel summary', '.panel button'], rules: ['.btn', '.tab', '.tool', '.stat', '.field', '.rules-tog', '.rules-index-item'] };
for (const tab of ['overview', 'rules']) {
  test(`at 390px each listed control on ${tab} is 44px high or more`, () => {
    const w = page(390, tab);
    const { short, seen } = shortOnes(w);
    for (const sel of DRAWN[tab]) assert.ok(seen.has(sel), `${tab} draws a ${sel} to check`);
    assert.deepEqual(short, [], `${tab} at 390px: each control is 44px high or more`);
  });
}

// Bug it catches: between 701px and 1100px the head line kept its status and times on the first line (932px wide in
// an 820px window). The status and times wrap on a second line, the buttons are on a third, and the bar clips at the
// window's width.
test('at 1024px and 768px the head line puts its status and times on line 2 and its buttons on line 3', () => {
  for (const width of [1024, 768]) {
    const w = page(width, 'overview');
    assert.equal(style(w, '.top').gridTemplateColumns, 'auto minmax(0px, 1fr)', `${width}px: the name and the tiles share line 1`);
    const meta = style(w, '.top-meta');
    assert.deepEqual([meta.gridRow, meta.gridColumn, meta.flexWrap, meta.whiteSpace], ['2', '1 / -1', 'wrap', 'normal'], `${width}px: the status and times wrap on line 2`);
    assert.deepEqual([style(w, '.top-actions').gridRow, style(w, '.top-actions').gridColumn], ['3', '1 / -1'], `${width}px: the buttons on line 3`);
    // jsdom resolves 100vw by its own fixed window, so the limit is read as set, not by its value.
    assert.notEqual(style(w, '.top').maxWidth, 'none', `${width}px: the bar has a width limit`);
    assert.equal(style(w, '.top').overflowX, 'clip', `${width}px: the bar is never wider than the window`);
  }
});

// Bug it catches: the tablet's rule reaching the phone or the desktop: at 390px the times and Menu leave line 2, at
// 1440px the head line becomes three.
test('at 1440px the head line stays one line, and at 390px the times and Menu stay on line 2', () => {
  const wide = page(1440, 'overview');
  assert.equal(style(wide, '.top').gridTemplateColumns, 'auto 1fr auto auto', '1440px: one line');
  assert.equal(style(wide, '.top-meta').whiteSpace, 'nowrap', '1440px: the times on the head line');
  const phone = page(390, 'overview');
  assert.deepEqual([style(phone, '.top-actions').gridRow, style(phone, '.top-actions').gridColumn], ['2', '4'], '390px: Menu on line 2');
  assert.equal(style(phone, '.top-meta').display, 'contents', '390px: the times are cells of the head');
});

// Bug it catches: the open issues' rows wider than a phone pushed the page sideways; the panel's body scrolls instead.
test('at 390px All open issues scrolls in its panel, not the page', () => {
  const w = page(390, 'overview');
  assert.equal(style(w, '#panel-rules-issues .panel-body').overflowX, 'auto');
});
