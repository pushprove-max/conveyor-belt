// SPDX-License-Identifier: Apache-2.0
// The head's name on its slim moving belt (issue 343): motion changes no box, a small phone keeps the belt inside
// the name's box, and a screen reader still hears "Conveyor Board". Shared setup: dashboard-view.helpers.mjs.
// jsdom lays nothing out, so the sizes are held by what the stylesheet lets the motion touch.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { css, boot, $ } from './dashboard-view.helpers.mjs';

const START = '/* ---- the name\'s belt ---- */', END = '/* ---- end of the name\'s belt ---- */';
const belt = css.slice(css.indexOf(START), css.indexOf(END));
const PARTS = ['belt', 'roller', 'lane', 'parcel'];
const rule = (text, sel) => {
  const m = new RegExp(`(?:^|\\n)\\s*${sel.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')} \\{([^}]*)\\}`).exec(text);
  assert.ok(m, `a rule for ${sel}`);
  return m[1];
};
// One page with motion on, read by the motion case and the screen-reader case: a boot is most of the file's time.
const on = boot();
// The rules of a stylesheet text, by each selector of a list, later declarations over earlier ones. Every
// declaration is read, the last one with or without its semicolon; one that is not `prop: value` fails, naming its
// rule, so no declaration is skipped before the box check sees it.
const rulesOf = (text, into = {}) => {
  for (const [, sels, body] of text.replace(/\/\*[^]*?\*\//g, '').matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
    const decls = body.split(';').map((s) => s.trim()).filter(Boolean).map((s) => {
      const m = /^([a-z-]+)\s*:\s*(\S[^]*)$/.exec(s);
      assert.ok(m, `${sels.trim()} has a declaration this reader does not understand: ${s}`);
      return [m[1], m[2].trim()];
    });
    for (const sel of sels.split(',').map((s) => s.trim())) {
      into[sel] = { ...into[sel] };
      for (const [prop, val] of decls) into[sel][prop] = val;
    }
  }
  return into;
};
const px = (v, what) => {
  const m = /^(-?\d*\.?\d+)(px)?$/.exec(v);
  assert.ok(m && (m[2] || Number(m[1]) === 0), `${what} is a length in px, not ${v}`);
  return Number(m[1]);
};
// The phone rules: the 420 px block that holds the name's rules, to its closing brace.
const phoneAt = css.indexOf('.brand .word', css.indexOf('@media (max-width: 420px)', css.indexOf(END)));
const phone = css.slice(css.lastIndexOf('@media (max-width: 420px)', phoneAt), css.indexOf('\n}', phoneAt));
// The box of an out-of-flow part in a name box `w` wide, from the bottom-left of its padding box: [x0, x1, y0, y1].
// Every part is border-box (app.css's `* { box-sizing: border-box; }`), so width and height are its whole box.
// Only the properties below are understood; any other one (a margin, a transform, top, inset) could move the box
// where this sum does not see it, so it fails the case, naming the rule, rather than being skipped.
const BOX_PROPS = ['position', 'left', 'right', 'bottom', 'width', 'height', 'overflow', 'border', 'border-radius',
  'background', 'background-color', 'animation', 'pointer-events'];
const boxOf = (d, sel, w) => {
  for (const [prop, val] of Object.entries(d)) {
    assert.ok(BOX_PROPS.includes(prop), `${sel} sets ${prop}: ${val}, which the box check does not understand`);
  }
  assert.equal(d.position, 'absolute', `${sel} is out of flow`);
  assert.ok(d.left !== undefined || d.right !== undefined, `${sel} sets its left or right`);
  const len = (p) => (d[p] === undefined ? null : px(d[p], `${sel} ${p}`));
  const [left, right, width, bottom, height] = ['left', 'right', 'width', 'bottom', 'height'].map(len);
  assert.ok(bottom !== null && height !== null, `${sel} sets its bottom and height`);
  assert.ok(width !== null || (left !== null && right !== null), `${sel} sets its width or both its sides`);
  const x0 = left !== null ? left : w - right - width;
  return [x0, width !== null ? x0 + width : w - right, bottom, bottom + height];
};
// What a screen reader reads: the text outside every aria-hidden part, its spaces collapsed.
const spoken = (el) => {
  if (el.nodeType === 3) return el.textContent;
  if (el.nodeType !== 1 || el.getAttribute('aria-hidden') === 'true') return '';
  return Array.from(el.childNodes, spoken).join('');
};

test('the belt\'s motion changes no box: the head and the name are the same size with motion on and under reduced motion', () => {
  assert.ok(css.indexOf(START) > 0 && css.indexOf(END) > css.indexOf(START), 'the name\'s belt is one marked section');
  // Each moving part is out of flow, so neither it nor its motion sizes the name, the .brand box or the head.
  for (const p of PARTS) assert.match(rule(belt, `.brand .${p}`), /position: absolute;/, `.${p} is out of flow`);
  assert.match(rule(belt, '.brand .belt::before'), /position: absolute;/);
  assert.match(rule(belt, '.brand .belt'), /overflow: hidden;/, 'the moving tread is clipped to the belt');
  // The motion is transform and opacity only, which move nothing else; this was a background-position in the
  // mockup, held to transform here.
  const used = Array.from(belt.matchAll(/animation: (\w+) /g), (m) => m[1]);
  assert.deepEqual(used.sort(), ['brandfade', 'brandride', 'brandspin', 'brandtread'], 'tread, rollers, ride and fade all move');
  for (const name of used) {
    const body = new RegExp(`@keyframes ${name} \\{((?:[^{}]*\\{[^{}]*\\})+)\\s*\\}`).exec(belt);
    assert.ok(body, `@keyframes ${name} is in the belt's section`);
    for (const [, prop] of body[1].matchAll(/([a-z-]+)\s*:/g)) assert.ok(['transform', 'opacity'].includes(prop), `${name} animates ${prop}`);
  }
  // Reduced motion (the system's and the page's own switch) stops the animations and touches nothing else, so the
  // belt still shows at the same size; the parcel, drawn only by its animation, is not left standing at one end.
  for (const [, body] of css.matchAll(/(?:prefers-reduced-motion: reduce\) \{\s*|:root\[data-motion="off"\][^{]*)\{([^}]*)\}/g)) {
    assert.equal(body.trim(), 'animation: none !important; transition: none !important;');
  }
  assert.match(rule(belt, '.brand .parcel'), /opacity: 0;/);
  assert.doesNotMatch(rule(belt, '.brand .belt'), /animation/, 'the belt itself is drawn with no motion');
  // And the page itself sets nothing on the name by motion: the head's markup is the same either way.
  const off = boot({ reducedMotion: true });
  assert.equal(off.document.documentElement.dataset.motion, 'off');
  assert.equal($(off, '.top .brand').outerHTML, $(on, '.top .brand').outerHTML);
});

test('on a phone under 420 px the belt and rollers stay inside the name\'s box and the name shortens inside it', () => {
  // jsdom lays nothing out, so each part's box is worked out from the rules that apply to it, the phone rules over
  // the belt's own, and checked to sit inside the name's box: a negative roller offset or a part below the bottom
  // padding fails here, as it hung outside the box and was cut off by the h1.
  assert.ok(phoneAt > 0 && phone.startsWith('@media (max-width: 420px) {'), 'the name has rules for a phone under 420 px');
  const desk = rulesOf(belt), small = rulesOf(phone.slice(phone.indexOf('{') + 1), rulesOf(belt));
  const sels = ['.brand .belt', '.brand .lane', ['.brand .roller', '.brand .roller.l'], ['.brand .roller', '.brand .roller.r']];
  const merged = (r, s) => [s].flat().reduce((o, k) => {
    assert.ok(r[k], `a rule for ${k}`);
    return { ...o, ...r[k] };
  }, {});
  const pad = (r) => {
    const d = r['.brand .word'];
    if (d.padding) {
      const p = d.padding.split(/\s+/).map((v) => px(v, '.brand .word padding'));
      return { bottom: p[2] ?? p[0], side: p[1] ?? p[0] };
    }
    return { bottom: px(d['padding-bottom'], '.brand .word padding-bottom'), side: 0 };
  };
  // At every width the belt, its lane and the rollers sit in the name's bottom padding (issue 347), not below it.
  for (const [name, r] of [['desktop', desk], ['phone', small]]) {
    const p = pad(r);
    for (const s of sels) {
      const [, , y0, y1] = boxOf(merged(r, s), [s].flat().at(-1), 100);
      assert.ok(y0 >= 0 && y1 <= p.bottom, `on the ${name}, ${[s].flat().at(-1)} spans ${y0}..${y1} px, outside the name's ${p.bottom} px bottom padding`);
    }
  }
  // On the phone they also stay inside the box's sides, at a narrow and a wide name, so the box's clip cuts none.
  for (const w of [60, 240]) {
    for (const s of sels) {
      const [x0, x1] = boxOf(merged(small, s), [s].flat().at(-1), w);
      assert.ok(x0 >= 0 && x1 <= w, `on a phone with a ${w} px name, ${[s].flat().at(-1)} spans ${x0}..${x1} px, outside the box`);
    }
  }
  // The name shortens inside its own box: a block that may shrink and cuts its text with an ellipsis. As an
  // inline-block, the whole name was clipped by the head's ellipsis.
  const word = small['.brand .word'];
  assert.equal(pad(small).side, 6, 'the name keeps 6 px each side, where the belt ends');
  for (const [prop, val] of [['display', 'block'], ['min-width', '0'], ['overflow', 'hidden'], ['text-overflow', 'ellipsis']]) {
    assert.equal(word[prop], val, `on a phone .brand .word has ${prop}: ${val}`);
  }
});

// Catches a reader that drops a declaration with no semicolon: `{ left: 0; margin-left: -6px }` clips the roller,
// but the margin never reached the box check, so the phone case passed.
test('the phone check reads every declaration of a rule, the last one with no semicolon too, and refuses one it cannot read', () => {
  const roller = '.brand .roller { position: absolute; bottom: 0; width: 6px; height: 6px; }\n';
  const lastNoSemi = rulesOf(`${roller}.brand .roller.l { left: 0; margin-left: -6px }`);
  assert.deepEqual(lastNoSemi['.brand .roller.l'], { left: '0', 'margin-left': '-6px' }, 'the margin is read');
  const d = { ...lastNoSemi['.brand .roller'], ...lastNoSemi['.brand .roller.l'] };
  assert.throws(() => boxOf(d, '.brand .roller.l', 60), /\.brand \.roller\.l sets margin-left: -6px/);
  // An empty rule, stray semicolons and two rules for one selector, the later one over the earlier.
  assert.deepEqual(rulesOf('.a { }\n.b { ; left: 0;; right: 1px }\n.b { left: 2px }'), { '.a': {}, '.b': { left: '2px', right: '1px' } });
  assert.throws(() => rulesOf('.brand .roller.l { left: 0; margin-left -6px }'), /\.brand \.roller\.l has a declaration .*: margin-left -6px/);
  assert.throws(() => rulesOf('.brand .roller.l { left: 0; margin-left }'), /\.brand \.roller\.l has a declaration .*: margin-left$/);
});

test('the head\'s name reads "Conveyor Board" to a screen reader; the belt\'s parts are hidden from it', () => {
  const h1 = $(on, '.top .brand h1');
  assert.equal(spoken(h1).replace(/\s+/g, ' ').trim(), 'Conveyor Board');
  const word = h1.querySelector('.word');
  assert.ok(word, 'the name sits on its belt');
  for (const p of ['belt', 'roller.l', 'roller.r', 'lane']) {
    const el = word.querySelector(`:scope > .${p}`);
    assert.ok(el, `.${p} is drawn`);
    assert.equal(el.getAttribute('aria-hidden'), 'true', `.${p} is hidden from a screen reader`);
  }
  assert.ok(word.querySelector('.lane > .parcel'), 'the parcel rides in its lane');
  assert.equal(word.querySelector('.w').textContent, 'Conveyor');
});
