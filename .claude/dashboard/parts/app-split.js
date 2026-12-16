// SPDX-License-Identifier: Apache-2.0
// The umbrella of a split, the one source of its rules for the Board and for /units: the Board loads this file before
// app-track.js (DASH_APP.parts), and /units imports it (hooks/sources.ts). It sets DASH_SPLIT on the global object, as
// it uses nothing of the page.
(() => {
  'use strict';
  // splitUmbrella: the card that split its issue (the rule Split large issues On, splitfile(), lib/slices.sh), closed
  // on its split line with result split (splitroot, pylib/snapshot/metrics.py), which landed nothing; Landed today counts every
  // other row as a landing.
  const splitUmbrella = (c) => c.step === 'closed' && Boolean(c.split) && c.split.result === 'split';
  // splitNotBuilt: such an umbrella with its parts filed as issues (split.filed) or made cards with no issue
  // (split.cards), which still have to land: not already fixed. One that filed no part reads as already fixed.
  // The Board collector already provides sliced on live and history rows (dashboard_panels.sh); /units reads raw
  // snapshot rows directly without the collector, so split.filed / split.cards stay as fallback when sliced is absent.
  const splitNotBuilt = (c) => splitUmbrella(c) && (typeof c.sliced === 'boolean' ? c.sliced : [c.split.filed, c.split.cards].some((x) => Array.isArray(x) && x.length > 0));
  globalThis.DASH_SPLIT = { splitUmbrella, splitNotBuilt };
})();
