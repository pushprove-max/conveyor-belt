// SPDX-License-Identifier: Apache-2.0
// Redesign B at desktop, tablet and phone widths: at 1024px and 768px the head line puts its status and times on a
// second line and its buttons on a third, so it is never wider than the window; at 390px each control of Overview and
// Rules is 44px high or more. jsdom lays nothing out and applies no @media rule, so cssAt() keeps the @media blocks of
// app.css that match a window of the given width, unwrapped, and drops the others; each case then reads the computed
// styles of the drawn page. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, cssAt, deliver, full, openEvery, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// edit(d) changes the snapshot before it is sent; open names the closed panels to draw.
function page(width, tab, edit = () => {}, open = []) {
  const w = boot({ width, tab, open }), d = full();
  edit(d);
  deliver(w, d);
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

// The long paths of the three cases below: no space, so only a break anywhere keeps them inside a panel. jsdom lays
// nothing out, so each case draws its panel from a snapshot and reads the computed styles that break or scroll it.
const LONG = '.claude/scripts/__tests__/dashboard-view.rules-followupdepth.test.mjs';
const LONG_SH = 'conveyor/lib/a-very-long-file-name-with-no-space-in-it.sh';
// Each long-path part is set to break anywhere, to shrink in a flex or grid row and never be wider than its row.
function breaks(w, el, what) {
  assert.ok(el, `${what} is drawn`);
  const s = w.getComputedStyle(el);
  assert.deepEqual([s.overflowWrap, s.minWidth, s.maxWidth], ['anywhere', '0px', '100%'], `${what} breaks inside its panel`);
}

// Bug it catches: at 1440px a Health row's file path (.finding-file, .why-code) ran past its Small panel, and its
// head's text (.finding-text) was held to one cut line by white-space: nowrap, so overflow-wrap could not break it.
test('at 1440px a long path in a Health row breaks onto more lines inside the panel', () => {
  const w = page(1440, 'overview', (d) => {
    // Its repository on GitHub, so the file is drawn as a link (.finding-file).
    Object.assign(d.panels.health.data.records[0], { repoUrl: 'https://github.com/example/sample',
      flaky: [{ case: `${LONG}: one`, count: 2, cards: 0, issue: null, files: [LONG] }] });
  });
  // Show output builds its lines only once opened (#2628): opened as a reader does.
  openEvery(w, w.document.querySelector('#panel-health details.output:has(> ul.flaky-list)'));
  const text = Array.from(w.document.querySelectorAll('#panel-health .finding-text')).find((el) => el.textContent === LONG);
  assert.ok(text, `the Health row names ${LONG}`);
  assert.deepEqual([w.getComputedStyle(text).whiteSpace, w.getComputedStyle(text).overflowWrap], ['normal', 'anywhere'], `the row of ${LONG} wraps`);
  breaks(w, text.querySelector('.finding-file'), `the file link of ${LONG}`);
  breaks(w, text.querySelector('.finding-file .why-code'), `the code span of ${LONG}`);
});

// Bug it catches: at 1440px a Self-heals row's title (.sh-row-title) was one line cut by white-space: nowrap, and its
// finding line (.declined-line), code span and place (.sh-at) ran past the panel.
test('at 1440px a long path in a Self-heals row breaks onto more lines inside the panel', () => {
  const finding = `[P2] ${LONG_SH}:170 \`${LONG_SH}\` misses a card. Proof: ${LONG_SH}:170 reads the list first`;
  const w = page(1440, 'selfheals', (d) => {
    d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
      entries: [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', id: 'h0000000000a1', card: 'c3-a1', issue: 63, url: null,
        from: 'review', seen: null, sightings: null, time: null, area: 'area:board', effect: 'self-heals', why: 'w', heal: 'again', finding }],
      docs: { areas: [], entries: [] }, dropped: [] }];
  });
  const title = w.document.querySelector('#panel-selfheals .sh-entries .sh-row .sh-row-title');
  assert.ok(title, 'the Self-heals row is drawn');
  assert.deepEqual([w.getComputedStyle(title).whiteSpace, w.getComputedStyle(title).overflowWrap], ['normal', 'anywhere'], `the title of ${finding} wraps`);
  breaks(w, title.querySelector('.declined-line'), `the finding line of ${finding}`);
  breaks(w, title.querySelector('.why-code'), `the code span of ${finding}`);
  const at = title.closest('.sh-row').querySelector('.sh-at'), s = w.getComputedStyle(at);
  assert.deepEqual([s.overflowWrap, s.minWidth], ['anywhere', '0px'], `the place of ${finding} breaks inside its flex row`);
});

// Bug it catches: at 1440px Cost's table of 8 columns (.tests-table.picks) was wider than a Small panel: its cells did
// not break and the table had no box that scrolls it in its panel.
test('at 1440px the Cost picks table breaks its cells and scrolls inside its panel', () => {
  const w = page(1440, 'overview', (d) => {
    d.panels.cost.data.cards.picks = [{ repo: 'sample', group: LONG_SH, model: 'claude-sonnet-5-5', effort: 'medium', cards: 2, landed: 1, usd: null, firstTry: 1, reviews: 1, open: 1 }];
  }, ['cost']);
  const table = w.document.querySelector('#panel-cost table.tests-table.picks');
  assert.ok(table, 'the Cost panel draws its picks table');
  assert.ok(table.parentElement.classList.contains('tests-scroll'), 'the panel draws the table in its scroll box');
  assert.equal(w.getComputedStyle(table.parentElement).overflowX, 'auto', 'the picks table scrolls in its panel, not the page');
  for (const cell of [table.querySelector('th'), table.querySelector(`tr[data-group="${LONG_SH}"] td:nth-child(2)`)]) {
    assert.ok(cell, 'the picks table has a head and a row');
    assert.equal(w.getComputedStyle(cell).overflowWrap, 'anywhere', `the cell "${cell.textContent}" breaks inside the panel`);
  }
});

// Bug it catches: the open issues' rows wider than a phone pushed the page sideways; the panel's body scrolls instead.
test('at 390px All open issues scrolls in its panel, not the page', () => {
  const w = page(390, 'overview');
  assert.equal(style(w, '#panel-rules-issues .panel-body').overflowX, 'auto');
});
