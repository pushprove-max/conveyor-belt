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
  function quotePaneEl(inst, label, loc, lines, x, sha) {
    const { S, h } = inst.deps;
    const pane = h('div', 'sh-ssot-quote-pane'), head = h('div', 'sh-ssot-quote-head');
    pane.dataset.side = label.toLowerCase();
    const locStr = inst.locText(inst, loc);
    const placeEl = loc?.path && x.repoUrl
      ? S.ctx.text.codeEl(x.repoUrl, locStr, new Set([loc.path]), 'sh-file', sha || undefined).el
      : h('code', 'sh-at', locStr);
    head.append(h('strong', null, label), ...(loc?.symbol ? [h('code', 'sh-key', loc.symbol)] : []), placeEl);
    // shortcut: _audit_preview has no quote cut flag, use one if the snapshot adds it.
    if (lines.length && inst.cfg.key === 'ssot' && loc.quote.endsWith('…') && [...loc.quote].length === 1024) {
      head.append(S.ctx.chip('Quote may be cut. Check the source file.', 'warn'));
    } else if (lines.length) {
      const copy = window.DASH_APP.text.rawButton(loc.quote, 'Copy', 'btn-xs');
      copy.dataset.key = loc.quote;
      head.append(S.ctx.chip('Verified', 'ok'), copy);
    }
    const pre = h('ol', 'sh-ssot-code');
    if (!lines.length) {
      pre.append(h('li', 'sh-ssot-code-empty', 'Quote not read.'));
    } else {
      lines.forEach((ln) => {
        const li = h('li', `sh-ssot-code-line${inst.cfg.compare && ln.diff ? ' is-diff' : ''}`);
        if (inst.cfg.compare && ln.diff) li.dataset.diff = 'true';
        li.append(h('span', 'sh-ssot-ln', String(ln.line)), h('code', 'sh-ssot-src', ln.text || ' '));
        pre.append(li);
      });
    }
    pane.append(head, pre);
    return pane;
  }

  function quotesEl(inst, f, x, sha) {
    const { h } = inst.deps;
    const left = f[inst.leftKey], right = inst.cfg.right && f[inst.rightKey];
    const dq = diffQuotes(left?.quote, right?.quote, left?.startLine, right?.startLine);
    const quotes = h('div', 'vfy-quotes');
    quotes.append(quotePaneEl(inst, inst.cfg.left, left, dq.canonical, x, sha));
    if (right) quotes.append(quotePaneEl(inst, inst.cfg.right, right, dq.copy, x, sha));
    return quotes;
  }

  return { diffQuotes, quotesEl };
});
