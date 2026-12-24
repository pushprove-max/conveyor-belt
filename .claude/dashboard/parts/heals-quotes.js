// SPDX-License-Identifier: Apache-2.0
window.DASH_APP.part('heals-quotes', () => {
  'use strict';
  const DIFF_CAP = 200;

  function lcsKeep(a, b) {
    const m = a.length, n = b.length;
    if (m > DIFF_CAP || n > DIFF_CAP) {
      const ka = new Set(), kb = new Set(), lim = Math.min(m, n);
      for (let i = 0; i < lim; i += 1) if (a[i] === b[i]) { ka.add(i); kb.add(i); }
      return [ka, kb];
    }
    const dp = Array.from({ length: m + 1 }, () => new Uint16Array(n + 1));
    for (let i = m - 1; i >= 0; i -= 1) {
      for (let j = n - 1; j >= 0; j -= 1) {
        dp[i][j] = a[i] === b[j] ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
    const ka = new Set(), kb = new Set();
    let i = 0, j = 0;
    while (i < m && j < n) {
      if (a[i] === b[j]) { ka.add(i); kb.add(j); i += 1; j += 1; }
      else if (dp[i + 1][j] >= dp[i][j + 1]) i += 1;
      else j += 1;
    }
    return [ka, kb];
  }

  function diffQuotes(canonText, copyText, cStart = 1, kStart = 1) {
    const a = typeof canonText === 'string' && canonText !== '' ? canonText.split('\n') : [];
    const b = typeof copyText === 'string' && copyText !== '' ? copyText.split('\n') : [];
    const cs = Number.isInteger(cStart) && cStart > 0 ? cStart : 1;
    const ks = Number.isInteger(kStart) && kStart > 0 ? kStart : 1;
    const [ka, kb] = lcsKeep(a, b);
    return {
      canonical: a.map((text, i) => ({ line: cs + i, text, diff: !ka.has(i) })),
      copy: b.map((text, i) => ({ line: ks + i, text, diff: !kb.has(i) })),
    };
  }
  return diffQuotes;
});
