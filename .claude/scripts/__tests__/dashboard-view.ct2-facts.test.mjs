// SPDX-License-Identifier: Apache-2.0
// Board facts as parts (parts/app-facts.js, added to window.DASH_APP.text): the count tile (count), the measure
// (measure), the named thing (named) and a list of them (names), each drawn on the page in jsdom. One page is booted for the file. Shared
// setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, cases, css, cssAt } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
let w0 = null;
const T = () => (w0 ||= boot({ list: [] })).DASH_APP.text;
// A part's shape: its tag and classes, then each child's, with its text.
const shape = (el) => ({ tag: el.localName, cls: el.className, kids: Array.from(el.children, (c) => [c.localName, c.className, c.textContent]) });

// Bug it catches: a count drawn as words in a run of text: the number not first, not bold mono (b.fact-n), a failed
// count with no colour, or the kind colouring the word too (the class must sit on the tile, the colour on .fact-n).
test('count: a count above 0 with a kind is the number first in b.fact-n, then the word, with the kind on the tile and not dim', () => {
  const el = T().count(3, 'failed', 'bad');
  assert.deepEqual(shape(el), { tag: 'span', cls: 'fact-count fact-bad', kids: [['b', 'fact-n', '3'], ['span', 'fact-word', 'failed']] }, el.outerHTML);
  const ok = T().count(12, 'open');
  assert.equal(ok.className, 'fact-count', `no kind is no colour: ${ok.outerHTML}`);
  assert.equal(T().count(1, 'held', 'red').className, 'fact-count', 'a kind the Board does not know colours nothing');
});

// Bug it catches: a count of 0 looked like any other, and a 0 of a bad kind still drew red as if something failed.
test('count: a count of 0 is dim (fact-zero), with or without a kind; an empty count is not taken for 0', () => {
  const el = T().count(0, 'held by you');
  assert.deepEqual(shape(el), { tag: 'span', cls: 'fact-count fact-zero', kids: [['b', 'fact-n', '0'], ['span', 'fact-word', 'held by you']] }, el.outerHTML);
  assert.equal(T().count('0', 'failed', 'bad').className, 'fact-count fact-bad fact-zero', 'a 0 given as text is dim too');
  assert.equal(T().count('', 'failed').className, 'fact-count', 'an empty count is not a 0');
});

// Bug it catches: a measure as "label: value" text, and "x of y" with no bar, a bar past its end, or a bar from
// text that has no number in it.
test('measure: the label over the value; with of, "x of y" and a 90 px bar of the share, kept between 0 and the whole bar', () => {
  const plain = T().measure('Wall time', '4 min');
  assert.deepEqual(shape(plain), { tag: 'span', cls: 'fact-measure', kids: [['span', 'fact-label', 'Wall time'], ['span', 'fact-value', '4 min']] }, plain.outerHTML);
  assert.equal(plain.querySelector('.fact-bar'), null, 'no bar with no of');
  const m = T().measure('Test files', 7, 12), bar = m.querySelector('.fact-value > .fact-bar');
  assert.equal(m.className, 'fact-measure fact-share');
  assert.equal(m.querySelector('.fact-value').textContent.trim(), '7 of 12');
  assert.equal(bar.getAttribute('role'), 'img');
  assert.equal(bar.getAttribute('aria-label'), '7 of 12', 'the bar says its share in words');
  assert.equal(bar.querySelector('.fact-fill').style.width, '58%');
  const width = (v, of) => T().measure('x', v, of).querySelector('.fact-fill').style.width;
  assert.equal(width('$3', '$10'), '30%', 'money in a measure reads its number');
  assert.equal(width(0, 0), '0%', '0 of 0 is an empty bar, not NaN');
  assert.equal(width(5, 3), '100%', 'more than the whole is a full bar, no more');
  assert.equal(width('some', 'many'), '0%', 'text with no number is an empty bar');
  // Bug it catches (#2957 review): a share in percent ("33%") drew no bar, or read "33% of 100%".
  const share = T().measure('Block rate', '33.3%', '%');
  assert.deepEqual([share.className, share.querySelector('.fact-value').textContent.trim(), share.querySelector('.fact-bar').getAttribute('aria-label'), share.querySelector('.fact-fill').style.width],
    ['fact-measure fact-share', '33.3%', '33.3%', '33%'], share.outerHTML);
  assert.equal(width('120%', '%'), '100%', 'a percent above 100 is a full bar, no more');
});

// Bug it catches: a clock time's bar read the minutes alone ("3:10 of 10:00" drew 30%, "0:45 of 10:00" an empty bar),
// and a value that is a node (a rule's code span) was drawn as "[object HTMLElement]".
test('measure: share sets the bar of a value that is not a plain amount; a node value is drawn as it is', () => {
  const clock = T().measure('Runs', '3:10', '10:00', 190 / 600);
  assert.equal(clock.querySelector('.fact-value').textContent.trim(), '3:10 of 10:00');
  assert.equal(clock.querySelector('.fact-fill').style.width, '32%', 'the share given, not 3 of 10');
  assert.equal(T().measure('Runs', '9:00', '1:00', 9).querySelector('.fact-fill').style.width, '100%', 'a share over 1 is a full bar, no more');
  assert.equal(T().measure('Runs', '0:00', '1:00', NaN).querySelector('.fact-fill').style.width, '0%', 'a share that is not a number falls back to the amounts');
  const code = T().named('rule', 'over usual'), m = T().measure('Rule', code);
  assert.equal(m.querySelector('.fact-value > code'), code, m.outerHTML);
  assert.equal(m.querySelector('.fact-value').textContent, 'over usual');
});

// Bug it catches: an issue or a card drawn as bare text (no link chip), a file, test, rule, lane or commit drawn as
// plain text and not the Board's code span, or a href of any scheme (javascript:) made a link.
test('named: an issue or a card is a link chip; a file, a test, a rule, a lane or a commit is a code span', () => {
  const issue = T().named('issue', '#4508', 'https://github.com/example/repo/issues/4508');
  assert.deepEqual([issue.localName, issue.className, issue.textContent, issue.getAttribute('href'), issue.target, issue.rel],
    ['a', 'fact-id fact-issue', '#4508', 'https://github.com/example/repo/issues/4508', '_blank', 'noopener noreferrer']);
  const card = T().named('card', 'c1-12', '?card=c1-12');
  assert.deepEqual([card.localName, card.className, card.getAttribute('href'), card.target], ['a', 'fact-id fact-card', '?card=c1-12', ''], 'a page of the Board opens in place');
  for (const href of [undefined, 'javascript:alert(1)']) {
    const el = T().named('issue', '#7', href);
    assert.deepEqual([el.localName, el.className, el.getAttribute('href')], ['span', 'fact-id fact-issue', null], `href ${href}: a chip with no link`);
  }
  for (const kind of ['file', 'test', 'rule', 'lane', 'commit']) {
    const el = T().named(kind, 'deps.test.sh');
    assert.deepEqual([el.localName, el.className, el.textContent], ['code', `why-code fact-${kind}`, 'deps.test.sh'], kind);
  }
  const other = T().named('person', '<b>x</b>');
  assert.deepEqual([other.localName, other.className, other.textContent, other.children.length], ['span', '', '<b>x</b>', 0], 'any other kind is its text, as typed');
});

// Bug it catches: a long list of names drawn whole (or as a comma sentence), a "N more" with the wrong count, a button
// that does not open the others in place or loses the focus to the page, or an empty name drawn as an empty code span.
test('names: the first 3 as code and one button "N more" that opens the others in place; 3 or fewer have no button', () => {
  const codes = (el) => Array.from(el.querySelectorAll('code.fact-test'), (c) => c.textContent);
  const made = T().names('test', ['a', '', 'b', null, 'c', 'd', 'e']), el = w0.document.body.appendChild(made);
  try {
    assert.deepEqual(codes(el), ['a', 'b', 'c'], el.outerHTML);
    const more = el.querySelector('button.fact-more');
    assert.deepEqual([more.textContent, more.type], ['2 more', 'button']);
    more.click();
    assert.deepEqual(codes(el), ['a', 'b', 'c', 'd', 'e'], 'the others, in order, in its place');
    assert.equal(el.querySelector('button'), null, 'the button goes once they show');
    assert.equal(w0.document.activeElement, el, 'the focus stays in the list');
  } finally { el.remove(); }
  for (const list of [['a', 'b', 'c'], [], undefined]) {
    const few = T().names('test', list);
    assert.deepEqual([codes(few), few.querySelector('button')], [Array.isArray(list) ? list : [], null], `${JSON.stringify(list)}: no button`);
  }
});

// The tile's, the number's and the word's colours of each kind's tile and of a tile with no kind, as the page
// computes them with `sheet` in place: jsdom applies the cascade, var() and inheritance for color.
const colours = (sheet) => {
  T();
  const w = w0, st = w.document.createElement('style'), box = w.document.createElement('div');
  st.textContent = sheet;
  w.document.head.append(st);
  w.document.body.append(box);
  try {
    const col = (el) => w.getComputedStyle(el).color;
    const of = (el) => ({ tile: col(el), n: col(el.querySelector('.fact-n')), word: col(el.querySelector('.fact-word')) });
    const tile = (kind) => of(box.appendChild(T().count(3, 'failed', kind)));
    return { plain: tile(), kinds: Object.fromEntries(['ok', 'warn', 'bad', 'info'].map((k) => [k, tile(k)])) };
  } finally { st.remove(); box.remove(); }
};
// One window width inside each band that the sheet's @media width limits make (N and N+1 for each N px, and one
// below the lowest), smallest first: a colour rule set only for phones or only for one band is read too.
const bandWidths = (sheet) => {
  const px = [...sheet.matchAll(/@media[^{]*/g)].flatMap((m) => [...m[0].matchAll(/(\d+)px/g)].map((n) => Number(n[1])));
  return [...new Set([Math.min(320, ...px) - 1, ...px.flatMap((n) => [n, n + 1]), 1440])].sort((a, b) => a - b);
};
// The sheet with each @media feature that is not a width limit (prefers-color-scheme: dark, prefers-reduced-motion)
// made one that cssAt() always matches: cssAt() takes those features as false, so without this a rule set only for
// the dark theme or for reduced motion is never read.
const featuresOn = (sheet) => sheet.replace(/@media[^{]*/g, (m) => m.replace(/\((?!(?:min|max)-width:)[^)]*\)/g, '(min-width: 0px)'));
// Bug it catches: a kind that colours the tile or the word as well as the number, by any selector
// (`.fact-bad .fact-word`, a bare `.fact-word`, a colour on the tile that the word inherits), at any window width,
// in the dark theme or with reduced motion. The old check matched two selector texts only, so a descendant rule
// passed it; a check at one desktop width, or with the other features off, missed a rule inside such an @media block.
test('ct-shell.css: a kind colours the number, and never the tile or the word, at every width and media feature', () => {
  const check = (sheet) => {
    const seen = new Set();
    for (const [on, src] of [['features off', sheet], ['features on', featuresOn(sheet)]]) {
      for (const width of bandWidths(sheet)) {
        const at = cssAt(width, src), where = `${width}px, ${on}`;
        if (seen.has(at)) continue;
        seen.add(at);
        const { plain, kinds } = colours(at);
        assert.equal(plain.word, plain.tile, `${where}: the word has the plain tile's colour`);
        for (const [k, c] of Object.entries(kinds)) {
          assert.notEqual(c.n, plain.n, `${where}: ${k} colours the number`);
          assert.equal(c.tile, plain.tile, `${where}: ${k} does not colour the tile`);
          assert.equal(c.word, plain.tile, `${where}: ${k} does not colour the word`);
        }
      }
    }
  };
  check(css);
  // The reviews' proof inputs and the finding's other shapes: each puts a colour on a word or a tile, so the check
  // must fail. The last three are set only for phones, only in the dark theme and only with reduced motion, in
  // blocks with the conditions ct-shell.css's own blocks use.
  const wordRed = '.fact-bad > .fact-word { color: var(--bad); }';
  for (const [bad, msg] of [['.fact-bad .fact-word { color: var(--bad); }', /bad does not colour the word/],
    ['.fact-word { color: var(--bad); }', /the word has the plain tile's colour/],
    ['.fact-count.fact-warn { color: var(--warn); }', /warn does not colour the tile/],
    [`@media (max-width: 700px) { ${wordRed} }`, /\d+px, features off: bad does not colour the word/],
    [`@media (prefers-color-scheme: dark) { ${wordRed} }`, /features on: bad does not colour the word/],
    [`@media (prefers-reduced-motion: reduce) { ${wordRed} }`, /features on: bad does not colour the word/]]) {
    assert.throws(() => check(`${css}\n${bad}`), msg, bad);
  }
});

// Bug it catches: a row of tiles that is not a wrapping flex row, or a tile that cannot shrink, cuts a tile at a
// phone's width, or a 0 that is not dim. A rule test: jsdom has no layout, so the look is read from ct-shell.css's rules.
test('ct-shell.css: a row of tiles wraps, no tile is cut, and a 0 is dim', () => {
  const esc = (s) => s.replace(/[.>]/g, '\\$&');
  const rule = (sel) => (new RegExp(`(?:^|\\} )${esc(sel)} \\{([^}]*)\\}`, 'm').exec(css) || [])[1] || '';
  assert.match(rule('.fact-row'), /display: flex;/);
  assert.match(rule('.fact-row'), /flex-wrap: wrap/);
  for (const k of ['ok', 'warn', 'bad', 'info']) {
    assert.match(rule(`.fact-${k} > .fact-n`), new RegExp(`color: var\\(--${k}\\)`), `${k} colours the number`);
  }
  assert.match(rule('.fact-count.fact-zero'), /opacity: \.5/);
  assert.match(rule('.fact-count'), /max-width: 100%/);
  assert.match(rule('.fact-count > .fact-word'), /overflow-wrap: anywhere/);
  assert.match(rule('.fact-bar'), /width: 90px/);
});

// Bug it catches (#2957 review): a measure or a count tile with no reading ("—", marked .unknown) kept the full text
// colour, as .fact-value and .fact-n set their own, so a missing value did not look missing. jsdom applies the cascade.
test('ct-shell.css: a measure or a count tile marked unknown draws its "—" in the muted colour, as .unknown text is', () => {
  T();
  const w = w0, st = w.document.createElement('style'), box = w.document.createElement('div');
  st.textContent = cssAt(1440, css);
  w.document.head.append(st);
  w.document.body.append(box);
  try {
    const col = (el) => w.getComputedStyle(el).color;
    const mark = (el) => { el.classList.add('unknown'); return box.appendChild(el); };
    const muted = col(Object.assign(box.appendChild(w.document.createElement('span')), { className: 'unknown' }));
    const value = col(mark(T().measure('Lead', '—')).querySelector('.fact-value')), n = col(mark(T().count('—', 'fixes')).querySelector('.fact-n'));
    assert.deepEqual([value, n], [muted, muted], 'the "—" of a measure and of a count tile is muted');
    assert.notEqual(col(box.appendChild(T().measure('Lead', '4 min')).querySelector('.fact-value')), muted, 'a value that is there keeps the text colour');
  } finally { st.remove(); box.remove(); }
});
