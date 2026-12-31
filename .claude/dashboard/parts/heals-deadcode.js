// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const cfg = {
    key: 'deadcode', prefix: 'deadcode', title: 'Dead Code', name: 'dead code', subject: 'dead code',
    lede: 'Find test-only helpers, unreferenced production symbols and orphan modules.',
    first: 'Scan the full pinned commit for dead code while keeping cross-area references and entry points protected.',
    judge: 'A read-only model reviews possible dead code findings and drafts cards.',
    finding: 'dead code finding', left: 'Dead site', right: 'Test caller', leftKey: 'site', rightKey: 'caller',
    callouts: true,
    pairId: /^(?:test-only-symbol|unreferenced-symbol|orphan-module):[0-9a-f]{16}$/,
    conditions: [
      { label: 'Test-only', chip: 'test-only', tone: 'warn', priority: 'P2' },
      { label: 'Unreferenced', chip: 'unreferenced', tone: 'quiet', priority: 'P3' },
    ],
  };

  window.DASH_APP.part('heals-deadcode', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg, deps }));
})();
