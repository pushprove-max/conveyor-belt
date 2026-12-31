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
  const REDACTED_RX = /\[REDACTED:[A-Za-z0-9_:-]+\]/g;
  function appendQuoteText(h, el, text, highlight) {
    if (!highlight || !text || !text.includes('[REDACTED:')) {
      el.textContent = text || ' ';
      return;
    }
    let last = 0;
    REDACTED_RX.lastIndex = 0;
    for (let m; (m = REDACTED_RX.exec(text)) !== null;) {
      if (m.index > last) el.append(text.slice(last, m.index));
      el.append(h('span', 'sh-redacted', m[0]));
      last = m.index + m[0].length;
    }
    if (last < text.length) el.append(text.slice(last));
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
    if (lines.length && loc.quote.endsWith('…') && [...loc.quote].length === 1024) {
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
        const src = h('code', 'sh-ssot-src');
        appendQuoteText(h, src, ln.text, inst.cfg.highlightRedacted);
        li.append(h('span', 'sh-ssot-ln', String(ln.line)), src);
        pre.append(li);
      });
    }
    pane.append(head, pre);
    return pane;
  }

  function corroborationOf(f) {
    const c = f && f.corroboration;
    if (!c || typeof c !== 'object' || c.mode !== 'skeptic') return null;
    if (c.verdict !== 'confirmed' && c.verdict !== 'disputed' && c.verdict !== 'unavailable') return null;
    return c;
  }

  const isDisputed = (f) => corroborationOf(f)?.verdict === 'disputed';

  function corroborationBadgeEl(inst, f) {
    const c = corroborationOf(f);
    if (!c) return null;
    const { S } = inst.deps;
    if (c.verdict === 'confirmed') return S.ctx.chip('2/2 Confirmed', 'ok');
    if (c.verdict === 'disputed') return S.ctx.chip('Disputed by Skeptic', 'warn');
    return S.ctx.chip('Not cross-checked', 'quiet');
  }

  function corroborationStripEl(inst, f, x) {
    const c = corroborationOf(f);
    if (!c) return null;
    const { h, said } = inst.deps;
    const who = c.by ? ` (${c.by}${c.verdict === 'disputed' && c.counterLoc ? ` · ${c.counterLoc}` : ''})` : '';
    const head = c.verdict === 'confirmed'
      ? `Skeptic confirmed${who}:`
      : c.verdict === 'disputed'
        ? `Skeptic disputed${who}:`
        : `Skeptic unavailable${who}:`;
    const tail = c.verdict === 'disputed'
      ? ' Finding stays Open for owner override.'
      : c.verdict === 'unavailable'
        ? ' Finding stays Open and fileable.'
        : '';
    const cls = c.verdict === 'confirmed' ? 'is-ok' : c.verdict === 'disputed' ? 'is-warn' : 'is-quiet';
    const box = h('p', `sh-corr-strip ${cls}`);
    box.dataset.verdict = c.verdict;
    box.append(h('strong', null, head), ' ');
    const note = typeof c.note === 'string' ? c.note.trim() : '';
    const text = note ? (tail ? `${note}${/[.!?]$/.test(note) ? '' : '.'}${tail}` : note) : tail.trim();
    if (text) box.append(said(h('span', ''), text, x));
    return box;
  }

  function counterQuotePaneEl(inst, f, x, sha) {
    const c = corroborationOf(f);
    if (!c || c.verdict !== 'disputed' || !c.counterQuote) return null;
    const { S, h } = inst.deps;
    const loc = String(c.counterLoc || '');
    const m = /^([^:]+):([1-9][0-9]*)(?:-([1-9][0-9]*))?$/.exec(loc);
    const path = m ? m[1] : '';
    const startLine = m ? Number(m[2]) : 1;
    const pane = h('div', 'sh-ssot-quote-pane sh-corr-quote'), head = h('div', 'sh-ssot-quote-head');
    pane.dataset.side = 'counter-evidence';
    const placeEl = path && x.repoUrl
      ? S.ctx.text.codeEl(x.repoUrl, loc, new Set([path]), 'sh-file', sha || undefined).el
      : h('code', 'sh-at', loc || 'Pinned commit');
    head.append(h('strong', null, 'SKEPTIC COUNTER-EVIDENCE (Verified)'), placeEl);
    if (c.counterQuote.endsWith('…') && [...c.counterQuote].length === 1024) {
      head.append(S.ctx.chip('Quote may be cut. Check the source file.', 'warn'));
    } else {
      const copy = window.DASH_APP.text.rawButton(c.counterQuote, 'Copy', 'btn-xs');
      copy.dataset.key = c.counterQuote;
      head.append(copy);
    }
    const pre = h('ol', 'sh-ssot-code');
    c.counterQuote.split('\n').forEach((text, i) => {
      const li = h('li', 'sh-ssot-code-line');
      li.append(h('span', 'sh-ssot-ln', String(startLine + i)), h('code', 'sh-ssot-src', text || ' '));
      pre.append(li);
    });
    pane.append(head, pre);
    return pane;
  }

  function quotesEl(inst, f, x, sha) {
    const { h } = inst.deps;
    const left = f[inst.leftKey], right = inst.cfg.right && f[inst.rightKey];
    const dq = diffQuotes(left?.quote, right?.quote, left?.startLine, right?.startLine);
    const quotes = h('div', 'vfy-quotes');
    const leftLabel = typeof inst.cfg.leftLabel === 'function' ? inst.cfg.leftLabel(f) : inst.cfg.left;
    const rightLabel = typeof inst.cfg.rightLabel === 'function' ? inst.cfg.rightLabel(f) : inst.cfg.right;
    quotes.append(quotePaneEl(inst, leftLabel, left, dq.canonical, x, sha));
    if (right) quotes.append(quotePaneEl(inst, rightLabel, right, dq.copy, x, sha));
    const counter = counterQuotePaneEl(inst, f, x, sha);
    if (counter) quotes.append(counter);
    return quotes;
  }

  return { diffQuotes, quotesEl, corroborationOf, isDisputed, corroborationBadgeEl, corroborationStripEl };
});
