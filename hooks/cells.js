// SPDX-License-Identifier: Apache-2.0
// Width in terminal cells, as wcwidth counts them: per whole character (grapheme), 0 when every code point is
// zero-width or combining, 2 for emoji presentation or East Asian Wide/Fullwidth, else 1. `.length` is wrong for all three.
// The one rule for /units (hooks/elements.ts imports this file) and for the mockup frames of
// .claude/scripts/mockup-diff.mjs --frames. A plain script with no module syntax and no types, so Node reads it with
// no type guess and no warning: it sets CONVEYOR_CELLS.
(() => {
  const GRAPHEMES = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
  const ZERO = /^[\p{Mn}\p{Me}\p{Cf}]+$/u;
  const WIDE = /[\p{Emoji_Presentation}\u{FE0F}\u{1100}-\u{115F}\u{2E80}-\u{A4CF}\u{AC00}-\u{D7A3}\u{F900}-\u{FAFF}\u{FE30}-\u{FE4F}\u{FF00}-\u{FF60}\u{FFE0}-\u{FFE6}\u{20000}-\u{3FFFD}]/u;
  const cell = (g) => (ZERO.test(g) ? 0 : WIDE.test(g) ? 2 : 1);
  const cols = (t) => {
    let n = 0;
    for (const { segment } of GRAPHEMES.segment(t)) n += cell(segment);
    return n;
  };
  globalThis.CONVEYOR_CELLS = { GRAPHEMES, cell, cols };
})();
