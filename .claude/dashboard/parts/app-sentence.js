// SPDX-License-Identifier: Apache-2.0
// The first sentence of a text, shared by the Board (parts/app-track.js) and /pulse (hooks/actions.ts): the Board
// loads this file before app-track.js (DASH_APP.parts), and /pulse imports it. Panels with different fallback or
// trimming rules (such as panels/declined.js) keep their own. Sets DASH_SENTENCE on the global object, as it uses
// nothing of the page.
(() => {
  'use strict';
  const SENTENCE_RE = /^[^\n]*?[.!?](?=\s|$)/;
  // The first sentence of s (up to its first ., ! or ? before whitespace or end of line), or its first line, trimmed.
  const firstSentence = (s) => {
    const m = SENTENCE_RE.exec(s);
    return (m ? m[0] : s.split('\n')[0]).trim();
  };
  globalThis.DASH_SENTENCE = { firstSentence };
})();
