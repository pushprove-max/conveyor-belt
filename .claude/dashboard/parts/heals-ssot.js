// SPDX-License-Identifier: Apache-2.0
// SSOT Drift uses the same audit controls and filing rules as the other code audits.
(() => {
  'use strict';
  const cfg = {
    key: 'ssot', prefix: 'ssot', title: 'SSOT Drift', name: 'SSOT', subject: 'SSOT drift',
    lede: 'Compares repeated definitions, constants and rules against their single source of truth at a pinned commit.',
    first: 'Scans tracked source files at a pinned commit, verifies canonical vs copy quotes byte-for-byte, and drafts editable consolidation cards. Works even with 0 self-heals entries.',
    pick: 'Pick an SSOT finding to inspect verified quotes and edit its card.',
    judge: 'Read-only model reviews candidate groups and drafts consolidation cards.',
    finding: 'duplicate', left: 'Canonical', right: 'Copy', compare: true,
    pairId: /^(?:duplicate-helper|diverged-contract|wrapper-bypass):[0-9a-f]{16}$/,
    conditions: [
      { label: 'Diverged', chip: 'diverged', tone: 'bad', priority: 'P1' },
      { label: 'Bypass', chip: 'bypass', tone: 'warn', priority: 'P2' },
      { label: 'Exact copy', chip: 'exact', tone: 'quiet', priority: 'P3' },
    ],
  };

  window.DASH_APP.part('heals-ssot', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg, deps }));
})();
