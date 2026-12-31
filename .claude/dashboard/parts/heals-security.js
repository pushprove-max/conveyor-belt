// SPDX-License-Identifier: Apache-2.0
// Security code audit pane in the Code Audits hub: defensive findings, CWE, direct zero-LLM secret hygiene,
// redacted quote highlighting, and public-repo local-card filing notice.
(() => {
  'use strict';
  const detectorOf = (f) => f?.detectorKind || f?.detector
    || (typeof f?.pairId === 'string' && f.pairId.includes(':') ? f.pairId.split(':', 1)[0] : '');
  const hasRedacted = (f) => detectorOf(f) === 'exposed-secret'
    || (typeof f?.site?.quote === 'string' && f.site.quote.includes('[REDACTED:'));

  function calloutsEl(inst, f, x) {
    const { h, said } = inst.deps;
    const rows = [
      ['TRUST BOUNDARY', f.trustBoundary],
      ['DATAFLOW', f.dataflow],
      ['CHECKED', f.checked],
    ].filter(([, val]) => typeof val === 'string' && val.trim());
    if (!rows.length && !f.impact) return null;
    const wrap = document.createDocumentFragment();
    if (rows.length) {
      const grid = h('div', 'sh-sec-callouts');
      for (const [label, val] of rows) {
        const box = h('div', 'sh-sec-co');
        box.append(h('div', 'sh-sec-co-label', label), said(h('div', 'sh-sec-co-text'), val, x));
        grid.append(box);
      }
      wrap.append(grid);
    }
    if (typeof f.impact === 'string' && f.impact.trim()) {
      wrap.append(said(h('p', 'why-block'), `Impact: ${f.impact}`, x));
    }
    return wrap;
  }

  function repoBadgeEl(inst, data, x) {
    if (data?.repoVisibility !== 'public') return null;
    const { h } = inst.deps;
    return h('span', 'chip chip-purple', `Public repo · files local cards (no public ${window.DASH_TRACKER.issuePhrase(x?.repo)})`);
  }

  const cfg = {
    key: 'security', prefix: 'security', title: 'Security', name: 'security', subject: 'security',
    lede: 'Find injection, access-control, path, URL, decoding, verification, CI privilege and exposed-secret issues at a pinned commit.',
    first: 'Scan tracked files at a pinned commit. Hardcoded secrets and privileged CI configs report directly with zero model calls and pre-redacted quotes.',
    judge: 'A read-only model reviews possible security findings defensively and drafts fix cards.',
    finding: 'security finding', left: 'Site', right: 'Context', leftKey: 'site', rightKey: 'context',
    leftLabel: (f) => (hasRedacted(f) ? 'Site (Redacted)' : 'Site'),
    rightLabel: (f) => (detectorOf(f) === 'authz-parity' ? 'Context (Protected sibling)' : 'Context'),
    callouts: true,
    calloutsEl,
    repoBadgeEl,
    highlightRedacted: true,
    showUnjudgedCount: true,
    forceHeld: false,
    editLabel: 'Edit card',
    pairId: /^(?:untrusted-command|untrusted-query|untrusted-markup|untrusted-path|untrusted-url|unsafe-decode|authz-parity|weak-verification|exposed-secret|ci-privilege):[0-9a-f]{16}$/,
    conditions: [
      { label: 'Anyone', chip: 'anyone', tone: 'bad', priority: 'P1' },
      { label: 'Exposed secret', chip: 'exposed-secret', tone: 'bad', priority: 'P1' },
      { label: 'Signed-in user', chip: 'signed-in-user', tone: 'warn', priority: 'P2' },
      { label: 'Local or CI input', chip: 'local-ci', tone: 'quiet', priority: 'P3' },
    ],
  };

  window.DASH_APP.part('heals-security', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg, deps }));
})();
