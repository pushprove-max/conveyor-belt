// SPDX-License-Identifier: Apache-2.0
// Read-only pre-dispatch preview fetcher and renderer for Code Audits and Commit Patterns.
// Reuses existing Board primitives (ctx.h, ctx.chip, ctx.text.fill, .mk-bar).
// Loaded right before parts/heals-audit-watch.js (panels/index.js).
window.DASH_APP.auditPreview = (() => {
  'use strict';
  const fin = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const intFmt = (n) => n.toLocaleString('en-US');
  const qty = (n, one, many = `${one}s`) => `${intFmt(n)} ${n === 1 ? one : many}`;

  function paramsFromArgs(repo, audit, args) {
    const p = new URLSearchParams({ repo, audit });
    for (let i = 0; i < args.length; i += 2) {
      const flag = args[i], val = args[i + 1];
      if (typeof flag !== 'string' || !flag.startsWith('--') || typeof val !== 'string' || !val) continue;
      if (flag === '--preview' || flag === '--preview-id' || flag === '--continue' || flag === '--retry') continue;
      p.append(flag.slice(2), val);
    }
    return p;
  }

  async function fetchPreview(params, signal) {
    const res = await window.fetch('api/audit-preview?' + params.toString(), { cache: 'no-store', signal });
    if (!res.ok) {
      const msg = await res.text().catch(() => '');
      throw new Error(msg.trim() || `Preview request failed (${res.status}).`);
    }
    return res.json();
  }

  function fmtUsd(ctx, v) {
    if (typeof v !== 'number' || !Number.isFinite(v)) return null;
    if (v === 0) return '$0.00';
    if (v > 0 && v < 0.01) return '<$0.01';
    return typeof ctx.money === 'function' ? ctx.money(v, false) : `$${v.toFixed(2)}`;
  }

  function fmtRate(v) {
    if (typeof v !== 'number' || !Number.isFinite(v)) return '?';
    return `$${v < 0.01 ? v.toFixed(3).replace(/0+$/, '').replace(/\.$/, '') : v.toFixed(2)}`;
  }

  function factEl(h, label, value, tone) {
    const el = h('div', `sh-audit-preview-fact${tone ? ` is-${tone}` : ''}`);
    el.append(h('span', 'sh-audit-preview-label', label), h('strong', 'sh-audit-preview-val', value));
    return el;
  }

  function specText(preview) {
    const fmtOne = (s) => (s && s.model ? `${s.cli ? `${s.cli}:` : ''}${s.model}${s.effort ? `:${s.effort}` : ''}` : '');
    const list = [fmtOne(preview)].filter(Boolean);
    for (const fb of Array.isArray(preview.fallbacks) ? preview.fallbacks : []) {
      const t = fmtOne(fb);
      if (t) list.push(`fallback ${t}`);
    }
    if (preview.skeptic && preview.skeptic.model) list.push(`skeptic ${fmtOne(preview.skeptic)}`);
    return list.join(', ') || 'Default model';
  }

  function costRowEl(ctx, h, cost) {
    const row = h('div', 'sh-audit-preview-cost');
    const c = cost && typeof cost === 'object' ? cost : { state: 'unknown', reason: 'Cost estimate unavailable.' };
    if (c.state === 'zero') {
      row.append(ctx.chip('$0.00', 'ok'), h('span', 'sh-audit-preview-cost-text', 'No model calls planned for this scope.'));
      return row;
    }
    if (c.state === 'estimated' && fin(c.usd) !== null) {
      const med = fmtUsd(ctx, c.usd);
      const lo = fmtUsd(ctx, c.usdLow), hi = fmtUsd(ctx, c.usdHigh);
      const amount = lo && hi && lo !== hi ? `~${lo}–${hi} est.` : `~${med} est.`;
      const basis = c.basis === 'measured_different_effort' ? 'other effort' : 'measured';
      const detail = [];
      if (fin(c.perBatchUsd) !== null) detail.push(`~${fmtUsd(ctx, c.perBatchUsd)}/batch`);
      if (fin(c.sampleCalls) !== null) detail.push(`${qty(c.sampleCalls, 'past call')} (${basis})`);
      row.append(ctx.chip(amount, 'info'));
      if (detail.length) row.append(h('span', 'sh-audit-preview-cost-text', detail.join(' · ')));
      return row;
    }
    row.append(ctx.chip('Cost unknown', 'warn'));
    const msg = typeof c.reason === 'string' && c.reason ? c.reason : 'Insufficient pricing or usage data. Cost is unknown.';
    const text = h('span', 'sh-audit-preview-cost-text');
    ctx.text.fill(text, msg, null, new Set(), 'notes');
    row.append(text);
    if (c.ratesPerMillion && typeof c.ratesPerMillion === 'object') {
      const r = c.ratesPerMillion;
      row.append(h('span', 'sh-hint sh-audit-preview-rates',
        `Rates / 1M tokens: ${fmtRate(r.input)} in · ${fmtRate(r.output)} out · ${fmtRate(r.cacheRead)} cache read`));
    }
    return row;
  }

  function render(ctx, box, state, { label, cancelBtn }) {
    const h = ctx.h;
    const active = document.activeElement;
    const hadCancelFocus = Boolean(active && box.contains(active) && active.tagName === 'BUTTON');
    const restoreFocus = () => {
      if (hadCancelFocus && cancelBtn?.isConnected) ctx.focusQuiet(cancelBtn);
    };
    box.replaceChildren();
    const wrap = h('div', 'sh-audit-preview');
    if (state.phase === 'loading') {
      const head = h('div', 'sh-audit-preview-head');
      const sec = Math.max(0, Math.floor(state.elapsedSec || 0));
      const note = h('span', 'sh-audit-preview-status', `Preparing preview… · ${state.value} · ${sec} s`);
      note.setAttribute('role', 'status');
      head.append(note);
      const bar = h('div', 'mk-bar sh-audit-preview-progress'), fill = h('i');
      bar.setAttribute('aria-hidden', 'true');
      bar.append(fill);
      const acts = h('div', 'sh-audit-preview-actions');
      acts.append(cancelBtn);
      wrap.append(head, bar, acts);
      box.append(wrap);
      restoreFocus();
      return;
    }
    if (state.phase === 'error') {
      const err = h('p', 'sh-audit-preview-err');
      err.setAttribute('role', 'alert');
      ctx.text.fill(err, `Preview failed: ${state.error || 'Cannot prepare preview.'} No audit started.`, null, new Set(), 'notes');
      const acts = h('div', 'sh-audit-preview-actions');
      acts.append(h('span', 'sh-hint', `Select ${label} again to retry preview.`), cancelBtn);
      wrap.append(err, acts);
      box.append(wrap);
      restoreFocus();
      return;
    }
    const pv = state.preview || {};
    const cov = pv.coverage && typeof pv.coverage === 'object' ? pv.coverage : {};
    const isPat = pv.action === 'pattern-scan';
    const sha = isPat
      ? (typeof cov.headSha === 'string' && cov.headSha ? cov.headSha : (typeof pv.commit === 'string' ? pv.commit : ''))
      : (typeof pv.commit === 'string' ? pv.commit : '');
    const head = h('div', 'sh-audit-preview-head');
    const scope = isPat
      ? [cov.range || 'All history', pv.area || '', pv.source ? `source ${pv.source}` : ''].filter(Boolean).join(' · ')
      : (pv.area || 'All areas');
    const meta = h('span', 'sh-audit-preview-meta');
    meta.append(scope);
    if (sha) {
      const code = h('code', 'sh-ssot-sha', sha.slice(0, 7));
      code.title = sha;
      meta.append(' · SHA ', code);
    }
    meta.append(` · ${specText(pv)}`);
    head.append(meta);
    if (pv.reused === true) head.append(ctx.chip('Reused preview', 'quiet'));
    wrap.append(head);

    const facts = h('div', 'sh-audit-preview-facts');
    const batches = fin(cov.batchCount);
    if (isPat) {
      if (fin(cov.scannedCommits) !== null) facts.append(factEl(h, 'Commits scanned', intFmt(cov.scannedCommits)));
      if (fin(cov.bugCommits) !== null) facts.append(factEl(h, 'Bug commits', intFmt(cov.bugCommits)));
      if (fin(cov.selfHealsOpen) !== null) facts.append(factEl(h, 'Open self-heals', intFmt(cov.selfHealsOpen)));
      facts.append(factEl(h, 'Planned windows', batches !== null ? qty(batches, 'window') : 'Unknown',
        batches !== null && batches >= 10 ? 'warn' : ''));
    } else {
      const scanned = fin(cov.scannedFiles);
      const handled = fin(cov.handledGroups);
      const remPairs = fin(cov.remainingCandidates ?? cov.expectedPairs);
      const remGroups = fin(cov.remainingGroups ?? cov.includedGroups);
      facts.append(factEl(h, 'Files scanned', scanned !== null ? intFmt(scanned) : 'Unknown'));
      facts.append(factEl(h, 'Already handled', handled !== null ? qty(handled, 'group') : 'Unknown'));
      const candText = remPairs !== null
        ? (remGroups !== null && remGroups !== remPairs ? `${qty(remPairs, 'pair')} (${qty(remGroups, 'group')})` : qty(remPairs, 'candidate'))
        : 'Unknown';
      facts.append(factEl(h, 'Remaining', candText));
      facts.append(factEl(h, 'Planned batches', batches !== null ? qty(batches, 'wave') : 'Unknown',
        batches !== null && batches >= 10 ? 'warn' : ''));
      if (fin(cov.directFindings) !== null && cov.directFindings > 0) {
        facts.append(factEl(h, 'Direct (0 LLM)', intFmt(cov.directFindings)));
      }
      if (cov.checkpointReusable === true && fin(cov.resumedDecisions) > 0) {
        facts.append(factEl(h, 'Checkpoint kept', qty(cov.resumedDecisions, 'decision')));
      }
    }
    wrap.append(facts);
    if (cov.truncated === true) {
      const tw = h('p', 'sh-hint sh-audit-preview-note');
      tw.append(ctx.chip('Truncated', 'warn'), ` ${cov.truncationReason || 'Batch or size limit reached.'}`);
      wrap.append(tw);
    }

    wrap.append(costRowEl(ctx, h, pv.cost));
    if (pv.cost && typeof pv.cost.uncertainty === 'string' && pv.cost.uncertainty) {
      const note = h('p', 'sh-hint sh-audit-preview-note');
      ctx.text.fill(note, pv.cost.uncertainty, null, new Set(), 'notes');
      wrap.append(note);
    }
    const acts = h('div', 'sh-audit-preview-actions');
    const prompt = h('span', 'sh-audit-preview-status',
      batches === 0 ? `0 model calls will run. Select ${label} again to finish.` : `Select ${label} again to confirm and start.`);
    prompt.setAttribute('role', 'status');
    acts.append(prompt, cancelBtn);
    wrap.append(acts);
    box.append(wrap);
    restoreFocus();
  }

  return { paramsFromArgs, fetchPreview, render };
})();
